package lunarunlock;

import com.lunarclient.common.v1.Color;
import java.lang.instrument.ClassFileTransformer;
import java.lang.instrument.Instrumentation;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.security.ProtectionDomain;
import java.time.Instant;
import java.util.List;
import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassVisitor;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.MethodVisitor;
import org.objectweb.asm.Opcodes;

public final class UnlockAgent {
    private static final String LOGIN_RESPONSE = "com/lunarclient/websocket/cosmetic/v2/LoginResponse";
    private static final String EMOTE_LOGIN_RESPONSE = "com/lunarclient/websocket/emote/v1/LoginResponse";
    private static final String SPRAY_LOGIN_RESPONSE = "com/lunarclient/websocket/spray/v1/LoginResponse";
    private static final String BADGE_LOGIN_RESPONSE = "com/lunarclient/websocket/badge/v1/LoginResponse";
    private static final String HAS_ALL_FIELD = "hasAllCosmeticsFlag_";
    private static final String PLUS_COLOR_FIELD = "plusColor_";
    private static final String PLUS_COLORS_FIELD = "availableLunarPlusColors_";
    private static final Object LOG_LOCK = new Object();

    private UnlockAgent() {}

    public static void premain(String args, Instrumentation inst) {
        agentmain(args, inst);
    }

    public static void agentmain(String args, Instrumentation inst) {
        log("AGENT_START args=" + args + " java=" + System.getProperty("java.version"));
        try {
            inst.addTransformer(new UnlockTransformer(), true);
            log("TRANSFORMER_REGISTERED");
        } catch (Throwable t) {
            log("TRANSFORMER_REGISTER_FAILED " + t);
        }
    }

    private static Path logPath() {
        try {
            Path jar = Path.of(UnlockAgent.class.getProtectionDomain().getCodeSource().getLocation().toURI());
            Path agentFolder = jar.getParent();
            if (agentFolder != null && agentFolder.getParent() != null) {
                return agentFolder.getParent().resolve("agent.log");
            }
        } catch (Throwable ignored) {
        }
        return Path.of(System.getProperty("user.home"), ".lunarclient", "logs", "lunar-unlock-agent.log");
    }

    public static void log(String msg) {
        String line = "[" + Instant.now() + "] [LUNARUNLOCK] " + msg + System.lineSeparator();
        synchronized (LOG_LOCK) {
            try {
                Path p = logPath();
                if (p.getParent() != null) {
                    Files.createDirectories(p.getParent());
                }
                Files.writeString(p, line, StandardCharsets.UTF_8,
                        StandardOpenOption.CREATE, StandardOpenOption.APPEND);
            } catch (Throwable ignored) {
            }
        }
    }

    public static Color ensurePlusColor(Color current) {
        try {
            if (current != null && current.getColor() != 0) {
                return current;
            }
            return Color.newBuilder().setColor(0xFF55FF).build();
        } catch (Throwable t) {
            log("ensurePlusColor_FAILED " + t);
            return current;
        }
    }

    @SuppressWarnings("unchecked")
    public static List<Color> ensurePlusColors(List<Color> current) {
        try {
            if (current != null && !current.isEmpty()) {
                return current;
            }
            return List.of(Color.newBuilder().setColor(0xFF55FF).build());
        } catch (Throwable t) {
            log("ensurePlusColors_FAILED " + t);
            return current;
        }
    }

    private static final class UnlockTransformer implements ClassFileTransformer {
        @Override
        public byte[] transform(ClassLoader loader, String className, Class<?> classBeingRedefined,
                                ProtectionDomain protectionDomain, byte[] classfileBuffer) {
            if (className == null) {
                return null;
            }
            try {
                final boolean isLogin = LOGIN_RESPONSE.equals(className);
                final String ownershipFlagField = ownershipFlagField(className);
                final boolean hasPlusFlagMethod = !isLogin && ownershipFlagField == null
                        && hasObfuscatedPlusGetter(classfileBuffer);
                if (!isLogin && ownershipFlagField == null && !hasPlusFlagMethod) {
                    return null;
                }
                final String ownershipFlagGetter = ownershipFlagGetter(className);

                ClassReader cr = new ClassReader(classfileBuffer);
                ClassWriter cw = new ClassWriter(cr, ClassWriter.COMPUTE_MAXS);
                ClassVisitor cv = new ClassVisitor(Opcodes.ASM9, cw) {
                    @Override
                    public MethodVisitor visitMethod(int access, String name, String descriptor,
                                                     String signature, String[] exceptions) {
                        if (ownershipFlagField != null && "<init>".equals(name)) {
                            log("PATCH " + className + "." + name + descriptor + " force "
                                    + ownershipFlagField + "=true");
                            return new ConstructorFlagVisitor(className, ownershipFlagField,
                                    super.visitMethod(access, name, descriptor, signature, exceptions));
                        }
                        if (ownershipFlagGetter != null && ownershipFlagGetter.equals(name)
                                && "()Z".equals(descriptor)) {
                            log("PATCH " + className + "." + name + descriptor + " return true");
                            return emitBooleanTrue(access, name, descriptor, signature, exceptions,
                                    super.visitMethod(access, name, descriptor, signature, exceptions));
                        }
                        if (isLogin && "getPlusColor".equals(name)
                                && "()Lcom/lunarclient/common/v1/Color;".equals(descriptor)) {
                            log("PATCH " + className + "." + name + descriptor + " ensure non-zero plus color");
                            return emitEnsurePlusColor(access, name, descriptor, signature, exceptions,
                                    super.visitMethod(access, name, descriptor, signature, exceptions));
                        }
                        if (isLogin && "getAvailableLunarPlusColorsList".equals(name)
                                && "()Ljava/util/List;".equals(descriptor)) {
                            log("PATCH " + className + "." + name + descriptor + " ensure available plus colors");
                            return emitEnsurePlusColors(access, name, descriptor, signature, exceptions,
                                    super.visitMethod(access, name, descriptor, signature, exceptions));
                        }
                        if (hasPlusFlagMethod && "uahmzfbuhjazza".equals(name) && "()Z".equals(descriptor)
                                && (access & (Opcodes.ACC_ABSTRACT | Opcodes.ACC_NATIVE)) == 0) {
                            log("PATCH " + className + "." + name + descriptor + " force isLunarPlus=true");
                            return emitBooleanTrue(access, name, descriptor, signature, exceptions,
                                    super.visitMethod(access, name, descriptor, signature, exceptions));
                        }
                        return super.visitMethod(access, name, descriptor, signature, exceptions);
                    }
                };
                cr.accept(cv, 0);
                byte[] out = cw.toByteArray();
                log("TRANSFORM_OK " + className + " " + classfileBuffer.length + " -> " + out.length);
                return out;
            } catch (Throwable t) {
                log("TRANSFORM_SKIP " + className + " reason=" + t);
                return null;
            }
        }

        private String ownershipFlagField(String className) {
            if (LOGIN_RESPONSE.equals(className)) return HAS_ALL_FIELD;
            if (EMOTE_LOGIN_RESPONSE.equals(className)) return "hasAllEmotesFlag_";
            if (SPRAY_LOGIN_RESPONSE.equals(className)) return "hasAllSpraysFlag_";
            if (BADGE_LOGIN_RESPONSE.equals(className)) return "hasAllBadgesFlag_";
            return null;
        }

        private String ownershipFlagGetter(String className) {
            if (LOGIN_RESPONSE.equals(className)) return "getHasAllCosmeticsFlag";
            if (EMOTE_LOGIN_RESPONSE.equals(className)) return "getHasAllEmotesFlag";
            if (SPRAY_LOGIN_RESPONSE.equals(className)) return "getHasAllSpraysFlag";
            if (BADGE_LOGIN_RESPONSE.equals(className)) return "getHasAllBadgesFlag";
            return null;
        }

        private boolean hasObfuscatedPlusGetter(byte[] bytes) {
            final boolean[] found = new boolean[1];
            new ClassReader(bytes).accept(new ClassVisitor(Opcodes.ASM9) {
                @Override
                public MethodVisitor visitMethod(int access, String name, String descriptor,
                                                 String signature, String[] exceptions) {
                    if ("uahmzfbuhjazza".equals(name) && "()Z".equals(descriptor)
                            && (access & (Opcodes.ACC_ABSTRACT | Opcodes.ACC_NATIVE)) == 0) {
                        found[0] = true;
                    }
                    return null;
                }
            }, ClassReader.SKIP_CODE | ClassReader.SKIP_DEBUG | ClassReader.SKIP_FRAMES);
            return found[0];
        }

        private MethodVisitor emitBooleanTrue(int access, String name, String descriptor,
                                              String signature, String[] exceptions, MethodVisitor mv) {
            mv.visitCode();
            mv.visitInsn(Opcodes.ICONST_1);
            mv.visitInsn(Opcodes.IRETURN);
            mv.visitMaxs(0, 0);
            mv.visitEnd();
            return null;
        }

        private MethodVisitor emitEnsurePlusColor(int access, String name, String descriptor,
                                                  String signature, String[] exceptions, MethodVisitor mv) {
            mv.visitCode();
            mv.visitVarInsn(Opcodes.ALOAD, 0);
            mv.visitFieldInsn(Opcodes.GETFIELD, LOGIN_RESPONSE, PLUS_COLOR_FIELD,
                    "Lcom/lunarclient/common/v1/Color;");
            mv.visitMethodInsn(Opcodes.INVOKESTATIC, "lunarunlock/UnlockAgent", "ensurePlusColor",
                    "(Lcom/lunarclient/common/v1/Color;)Lcom/lunarclient/common/v1/Color;", false);
            mv.visitInsn(Opcodes.ARETURN);
            mv.visitMaxs(0, 0);
            mv.visitEnd();
            return null;
        }

        private MethodVisitor emitEnsurePlusColors(int access, String name, String descriptor,
                                                   String signature, String[] exceptions, MethodVisitor mv) {
            mv.visitCode();
            mv.visitVarInsn(Opcodes.ALOAD, 0);
            mv.visitFieldInsn(Opcodes.GETFIELD, LOGIN_RESPONSE, PLUS_COLORS_FIELD, "Ljava/util/List;");
            mv.visitMethodInsn(Opcodes.INVOKESTATIC, "lunarunlock/UnlockAgent", "ensurePlusColors",
                    "(Ljava/util/List;)Ljava/util/List;", false);
            mv.visitInsn(Opcodes.ARETURN);
            mv.visitMaxs(0, 0);
            mv.visitEnd();
            return null;
        }
    }

    private static final class ConstructorFlagVisitor extends MethodVisitor {
        private final String owner;
        private final String field;

        ConstructorFlagVisitor(String owner, String field, MethodVisitor mv) {
            super(Opcodes.ASM9, mv);
            this.owner = owner;
            this.field = field;
        }

        @Override
        public void visitInsn(int opcode) {
            if (opcode == Opcodes.RETURN) {
                super.visitVarInsn(Opcodes.ALOAD, 0);
                super.visitInsn(Opcodes.ICONST_1);
                super.visitFieldInsn(Opcodes.PUTFIELD, owner, field, "Z");
            }
            super.visitInsn(opcode);
        }
    }
}
