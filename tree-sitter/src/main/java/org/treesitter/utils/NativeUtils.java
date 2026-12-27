package org.treesitter.utils;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

public abstract class NativeUtils {
    private static final String LIB_PATH_PROPERTY = "tree-sitter-lib";
    private static final Set<String> loadedLibs = new HashSet<>();

    private static boolean isAndroid(){
        String vmName = System.getProperty("java.vm.name", "").toLowerCase(Locale.ROOT);
        String runtimeName = System.getProperty("java.runtime.name", "").toLowerCase(Locale.ROOT);
        return vmName.contains("dalvik") || runtimeName.contains("android");
    }

    /**
     * The Android ABI directory name for the current process.
     *
     * @return one of {@code arm64-v8a}, {@code armeabi-v7a}, {@code x86} or {@code x86_64}
     */
    private static String androidAbi(){
        String archName = System.getProperty("os.arch", "").toLowerCase(Locale.ROOT);
        if(archName.contains("aarch64") || archName.contains("arm64")){
            return "arm64-v8a";
        }else if(archName.contains("armv7") || archName.contains("armv6")
                || archName.contains("armv5") || archName.equals("arm")){
            return "armeabi-v7a";
        }else if(archName.equals("i686") || archName.equals("x86") || archName.contains("i386")){
            return "x86";
        }else if(archName.contains("x86_64") || archName.contains("amd64")){
            return "x86_64";
        }else{
            throw new RuntimeException(String.format("Does not support Android arch: %s", archName));
        }
    }

    /**
     * Converts a canonical library name such as {@code lib/tree-sitter} to the
     * Android library name {@code tree-sitter} used by {@link System#loadLibrary(String)}.
     */
    private static String androidLibraryName(String libName){
        String name = libName.replace('\\', '/');
        int slash = name.lastIndexOf('/');
        if(slash >= 0){
            name = name.substring(slash + 1);
        }
        int dot = name.lastIndexOf('.');
        if(dot > 0){
            name = name.substring(0, dot);
        }
        return name;
    }

    private static String getFullLibName(String libName){
        String osName = System.getProperty("os.name").toLowerCase(Locale.ROOT);
        String archName = System.getProperty("os.arch").toLowerCase(Locale.ROOT);
        String ext;
        String os;
        String arch;

        if (isAndroid()) {
            ext = "so";
            os = "linux-android";
        } else if(osName.contains("windows")){
            ext = "dll";
            os = "windows";
        }else if(osName.contains("linux")){
            ext = "so";
            os = "linux-gnu";
        }else if(osName.contains("mac")){
            ext = "dylib";
            os = "macos";
        }else{
            throw new RuntimeException(String.format("Does not support OS: %s", osName));
        }
        if(archName.contains("amd64") || archName.contains("x86_64")){
            arch = "x86_64";
        }else if(archName.contains("aarch64")){
            arch = "aarch64";
        }else{
            throw new RuntimeException(String.format("Does not support arch: %s", archName));
        }
        String[] parts = libName.split("/");
        StringBuilder stringBuilder = new StringBuilder();
        for(int i = 0; i < parts.length; i++){
            if(i == parts.length - 1){
                stringBuilder.append(String.format("%s-%s-%s.%s", arch, os, parts[i], ext));
            }else{
                stringBuilder.append(parts[i]);
                stringBuilder.append("/");
            }
        }
        return stringBuilder.toString();
    }

    /**
     * Get the path of the native lib, extracting it from the classpath to a
     * temporary directory if needed. Not supported on Android, where libraries
     * must be packaged in the APK; use {@link #loadLib(String)} instead.
     *
     * @param libName Canonical name of the library. e.g. 'lib/foo', 'bar'
     * @return The path of the native lib.
     */
    public synchronized static Path libFile(String libName) {
        if (isAndroid()) {
            throw new UnsupportedOperationException(
                "Native libraries cannot be extracted into the application data directory on Android. " +
                "Package lib" + androidLibraryName(libName) + ".so under jniLibs/<abi>/ and call loadLib instead.");
        }
        String fullLibName = getFullLibName(libName);

        // Check for user-defined library path
        String userDefinedPath = System.getProperty(LIB_PATH_PROPERTY);
        if (userDefinedPath != null) {
            Path customPath = Path.of(userDefinedPath).resolve(fullLibName);
            if (Files.exists(customPath)) {
                return customPath;
            }
        }

        String prefix = fullLibName.replace("/", "_").replace("\\", "_");
        String suffix = fullLibName.contains(".") ?
                fullLibName.substring(fullLibName.lastIndexOf(".")) : ".tmp";

        try (InputStream inputStream = NativeUtils.class.getClassLoader().getResourceAsStream(fullLibName)) {
            if (inputStream == null) {
                throw new RuntimeException(String.format("Can't open %s", fullLibName));
            }
            Path tempFile = Files.createTempFile("tree-sitter-ng-" + prefix, suffix);
            tempFile.toFile().deleteOnExit();
            Files.copy(inputStream, tempFile, StandardCopyOption.REPLACE_EXISTING);
            return tempFile;
        } catch (IOException e) {
            throw new RuntimeException("Failed to extract native library: " + fullLibName, e);
        }
    }

    /**
     * Load a native library. Thread and process safe.
     *
     * <p>On Android the library is loaded with {@link System#loadLibrary(String)}
     * from the APK; the {@code tree-sitter-lib} system property can point at a
     * directory containing {@code lib<name>.so} or at the file itself to override
     * that. On other platforms the library is extracted from the classpath using
     * the {@code arch-os-name.ext} naming convention.
     *
     * @param libName Canonical name of the library. e.g. 'lib/foo', 'bar'
     */
    public synchronized static void loadLib(String libName) {
        if (loadedLibs.contains(libName)) {
            return;
        }
        if (isAndroid()) {
            loadAndroidLib(libName);
        } else {
            Path path = libFile(libName);
            System.load(path.toAbsolutePath().toString());
        }
        loadedLibs.add(libName);
    }

    private static void loadAndroidLib(String libName) {
        String libraryName = androidLibraryName(libName);
        File override = androidLibOverride(libraryName);
        if (override != null) {
            System.load(override.getAbsolutePath());
            return;
        }
        try {
            System.loadLibrary(libraryName);
        } catch (UnsatisfiedLinkError e) {
            String abi;
            try {
                abi = androidAbi();
            } catch (RuntimeException ignored) {
                abi = "<unknown>";
            }
            UnsatisfiedLinkError error = new UnsatisfiedLinkError(
                "Failed to load Android native library 'lib" + libraryName + ".so' for ABI " + abi + ". " +
                "Package it under src/main/jniLibs/" + abi + "/ (or jni/" + abi + "/ in an AAR), " +
                "or point -D" + LIB_PATH_PROPERTY + "=<dir|file> at it.");
            error.initCause(e);
            throw error;
        }
    }

    private static File androidLibOverride(String libraryName) {
        String userDefinedPath = System.getProperty(LIB_PATH_PROPERTY);
        if (userDefinedPath == null || userDefinedPath.isEmpty()) {
            return null;
        }
        File candidate = new File(userDefinedPath);
        if (candidate.isFile()) {
            return candidate;
        }
        File inDir = new File(candidate, "lib" + libraryName + ".so");
        return inDir.isFile() ? inDir : null;
    }
}
