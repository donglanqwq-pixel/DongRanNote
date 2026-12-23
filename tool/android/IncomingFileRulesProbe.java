package com.donglan.dongrannote.probe;

import com.donglan.dongrannote.IncomingFileRules;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Objects;

/**
 * Independent Java regression probe, without JUnit or Gradle.
 *
 * Calls the actual, already-compiled release IncomingFileRules class. This file
 * does not implement or substitute that production class, org.junit, Android
 * framework classes, or a test runner. Scenarios correspond to the nine methods
 * in IncomingFileRulesTest.kt; fixture bytes and filenames are synthetic.
 */
public final class IncomingFileRulesProbe {
  private static final IncomingFileRules RULES = IncomingFileRules.INSTANCE;
  private static final long MIB = 1024L * 1024;
  private static int assertions;
  private static final List<Result> results = new ArrayList<>();

  @FunctionalInterface
  private interface CheckedAction { void run() throws Exception; }

  private record Result(String name, boolean passed, int assertions, String error) {}

  private static void check(boolean condition, String message) {
    assertions++;
    if (!condition) throw new AssertionError(message);
  }

  private static void equal(Object expected, Object actual, String message) {
    check(Objects.equals(expected, actual), message + ": expected " + expected + ", got " + actual);
  }

  private static void equalBytes(byte[] expected, byte[] actual, String message) {
    check(Arrays.equals(expected, actual), message);
  }

  private static void expectIOException(CheckedAction action, String message) throws Exception {
    assertions++;
    try { action.run(); }
    catch (IOException expected) { return; }
    throw new AssertionError(message + ": expected IOException");
  }

  private static void scenario(String name, CheckedAction action) {
    int before = assertions;
    try {
      action.run();
      results.add(new Result(name, true, assertions - before, null));
      System.out.println("PASS " + name + " (" + (assertions - before) + " assertions)");
    } catch (Exception | AssertionError error) {
      results.add(new Result(name, false, assertions - before, error.toString()));
      System.out.println("FAIL " + name + ": " + error);
    }
  }

  private static String sha256(Path file) throws Exception {
    return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(Files.readAllBytes(file)));
  }

  private static String quoted(String value) {
    if (value == null) return "null";
    StringBuilder output = new StringBuilder("\"");
    for (char c : value.toCharArray()) {
      switch (c) {
        case '\\' -> output.append("\\\\");
        case '"' -> output.append("\\\"");
        case '\n' -> output.append("\\n");
        case '\r' -> output.append("\\r");
        case '\t' -> output.append("\\t");
        default -> { if (c < 32) output.append(String.format("\\u%04x", (int) c)); else output.append(c); }
      }
    }
    return output.append('"').toString();
  }

  public static void main(String[] args) throws Exception {
    if (args.length != 5) {
      throw new IllegalArgumentException("Usage: IncomingFileRulesProbe report.json production.class production.kt original-test.kt kotlin-stdlib.jar");
    }
    Path report = Path.of(args[0]).toAbsolutePath().normalize();
    Path expectedClass = Path.of(args[1]).toAbsolutePath().normalize();
    Path productionSource = Path.of(args[2]).toAbsolutePath().normalize();
    Path testSource = Path.of(args[3]).toAbsolutePath().normalize();
    Path kotlinJar = Path.of(args[4]).toAbsolutePath().normalize();
    Path origin = Path.of(IncomingFileRules.class.getProtectionDomain().getCodeSource().getLocation().toURI());
    Path loadedClass = origin.resolve("com/donglan/dongrannote/IncomingFileRules.class").toAbsolutePath().normalize();
    if (!Files.isSameFile(loadedClass, expectedClass)) {
      throw new IllegalStateException("Production class was loaded from an unexpected location: " + loadedClass);
    }
    String classHashBefore = sha256(expectedClass);
    String sourceHashBefore = sha256(productionSource);
    System.out.println("Independent Java regression probe; NO JUnit, NO Gradle, NO Android device/emulator.");
    System.out.println("Production class: " + loadedClass);
    System.out.println("Production class SHA-256: " + classHashBefore);
    System.out.println("Java runtime: " + System.getProperty("java.runtime.version"));

    scenario("fileNamesDropPathsAndControlCharactersButKeepUnicode", () -> {
      equal("讲义.pdf", RULES.safeName("../../\\讲义\u0000.pdf\n"), "Path/control sanitization");
      equal("导入文件", RULES.safeName("/\u0000\n"), "Empty sanitized name fallback");
      check(RULES.safeName("x".repeat(500) + ".dlnote").endsWith(".dlnote"), "Long name retains extension");
      equal(240, RULES.safeName("x".repeat(500)).length(), "Maximum retained name length");
    });

    scenario("nativeExtensionsSurviveGenericMimeTypes", () -> {
      equal("课程.dlnote", RULES.importName("课程.dlnote", "application/octet-stream"), "Native note extension");
      equal("完整备份.dlbackup", RULES.importName("完整备份.dlbackup", "application/zip"), "Backup extension");
      equal("document.pdf", RULES.importName("document", "application/pdf"), "PDF MIME extension");
      equal("image.png", RULES.importName("image", "image/png"), "Image MIME extension");
    });

    scenario("unrelatedBinaryIsRejected", () ->
      expectIOException(() -> RULES.importName("install.apk", "application/octet-stream"), "Unrelated executable import"));

    scenario("unknownSizeStreamsAreCopiedExactlyWithinLimit", () -> {
      byte[] bytes = new byte[65537];
      for (int i = 0; i < bytes.length; i++) bytes[i] = (byte) (i % 251);
      ByteArrayOutputStream output = new ByteArrayOutputStream();
      equal((long) bytes.length, RULES.copyBounded(new ByteArrayInputStream(bytes), output, bytes.length), "Exact boundary byte count");
      equalBytes(bytes, output.toByteArray(), "Stream bytes must be preserved across chunk boundaries");
    });

    scenario("lyingOrMissingSizeCannotExceedLimit", () -> {
      ByteArrayOutputStream output = new ByteArrayOutputStream();
      expectIOException(() -> RULES.copyBounded(new ByteArrayInputStream(new byte[65537]), output, 65536), "One-byte oversize stream");
      check(output.size() <= 65536, "Output must never exceed the supplied limit");
    });

    scenario("emptyResourceIsRejected", () ->
      expectIOException(() -> RULES.copyBounded(new ByteArrayInputStream(new byte[0]), new ByteArrayOutputStream(), IncomingFileRules.MAX_FILE_BYTES), "Empty resource"));

    scenario("zeroLengthChunkCannotSpinForever", () -> {
      ByteArrayInputStream source = new ByteArrayInputStream(new byte[] {1, 2, 3});
      int[] bulkCalls = {0};
      InputStream oddStream = new InputStream() {
        @Override public int read() { return source.read(); }
        @Override public int read(byte[] buffer, int offset, int length) {
          if (++bulkCalls[0] > 8) throw new AssertionError("Zero-length stream made no bounded progress");
          return source.available() > 0 ? 0 : -1;
        }
      };
      ByteArrayOutputStream output = new ByteArrayOutputStream();
      equal(3L, RULES.copyBounded(oddStream, output, 3), "Single-byte fallback count");
      equalBytes(new byte[] {1, 2, 3}, output.toByteArray(), "Single-byte fallback preserves bytes");
      check(bulkCalls[0] <= 4, "Three-byte input should finish after at most four bulk reads");
    });

    scenario("clipboardPixelLimitsUseLongArithmetic", () -> {
      RULES.requireImageDimensions(6000, 4000);
      check(true, "Exactly 24 million pixels accepted");
      int[][] invalid = {{0, 100}, {-1, 100}, {100000, 100000}, {6001, 4000}};
      for (int[] dimensions : invalid) {
        expectIOException(() -> RULES.requireImageDimensions(dimensions[0], dimensions[1]),
          "Invalid/oversize dimensions " + dimensions[0] + "x" + dimensions[1]);
      }
    });

    scenario("platformMessageBudgetAdaptsToDeviceHeapWithoutExceedingArchiveLimit", () -> {
      equal(16L * MIB, RULES.transferLimit(64), "64 MiB heap budget");
      equal(64L * MIB, RULES.transferLimit(256), "256 MiB heap budget");
      equal(128L * MIB, RULES.transferLimit(2048), "Archive cap on large heap");
      equal(4L * MIB, RULES.transferLimit(0), "Minimum fallback heap budget");
    });

    boolean classUnchanged = classHashBefore.equals(sha256(expectedClass));
    boolean sourceUnchanged = sourceHashBefore.equals(sha256(productionSource));
    long passed = results.stream().filter(Result::passed).count();
    boolean success = results.size() == 9 && passed == 9 && classUnchanged && sourceUnchanged;
    StringBuilder json = new StringBuilder("{\n");
    json.append("  \"verification_kind\": \"independent_java_probe_without_junit\",\n");
    json.append("  \"description\": \"无JUnit的独立Java回归探针：直接调用已编译Android生产class\",\n");
    json.append("  \"executed_at\": ").append(quoted(Instant.now().toString())).append(",\n");
    json.append("  \"java_runtime\": ").append(quoted(System.getProperty("java.runtime.version"))).append(",\n");
    json.append("  \"production_class\": ").append(quoted(loadedClass.toString())).append(",\n");
    json.append("  \"production_class_sha256\": ").append(quoted(classHashBefore)).append(",\n");
    json.append("  \"production_source_sha256\": ").append(quoted(sourceHashBefore)).append(",\n");
    json.append("  \"original_junit_test_source_sha256\": ").append(quoted(sha256(testSource))).append(",\n");
    json.append("  \"kotlin_stdlib\": ").append(quoted(kotlinJar.toString())).append(",\n");
    json.append("  \"kotlin_stdlib_sha256\": ").append(quoted(sha256(kotlinJar))).append(",\n");
    json.append("  \"class_unchanged_during_probe\": ").append(classUnchanged).append(",\n");
    json.append("  \"source_unchanged_during_probe\": ").append(sourceUnchanged).append(",\n");
    json.append("  \"gradle_executed\": false, \"junit_executed\": false, \"android_device_tested\": false,\n");
    json.append("  \"fixture_data\": \"synthetic deterministic bytes and filenames\",\n");
    json.append("  \"scenario_count\": ").append(results.size()).append(", \"passed\": ").append(passed)
      .append(", \"assertions\": ").append(assertions).append(", \"success\": ").append(success).append(",\n");
    json.append("  \"scenarios\": [\n");
    for (int i = 0; i < results.size(); i++) {
      Result item = results.get(i);
      json.append("    {\"name\": ").append(quoted(item.name())).append(", \"passed\": ").append(item.passed())
        .append(", \"assertions\": ").append(item.assertions()).append(", \"error\": ").append(quoted(item.error())).append("}")
        .append(i + 1 == results.size() ? "\n" : ",\n");
    }
    json.append("  ]\n}\n");
    Files.createDirectories(report.getParent());
    Files.writeString(report, json, StandardCharsets.UTF_8);
    System.out.println("SUMMARY " + passed + "/" + results.size() + " scenarios passed; " + assertions + " assertions.");
    System.out.println("Production class/source unchanged: " + classUnchanged + "/" + sourceUnchanged);
    System.out.println("NOT a Gradle JUnit result; NOT Android runtime or device validation.");
    if (!success) System.exit(1);
  }
}
