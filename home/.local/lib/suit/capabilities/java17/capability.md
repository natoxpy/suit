Java 17 (OpenJDK): compile and run Java.
- Commands: `java`, `javac`, `jar`. Compile into /scratch when the project is read-only: `javac -d /scratch/<id>/classes $(find src -name '*.java')`.
- No Maven or Gradle, and dependency downloads are blocked in network mode `model`: say so if the task needs them.
