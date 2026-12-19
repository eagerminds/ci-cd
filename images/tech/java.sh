#!/usr/bin/env bash
# Java runner: JDK + Maven come from the base image (maven:3.9-eclipse-temurin-*).
# Gradle projects must use the Gradle Wrapper (./gradlew), the Gradle
# convention for reproducible builds.
set -Eeuo pipefail
java -version
mvn -v
