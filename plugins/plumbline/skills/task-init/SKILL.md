---
name: task-init
description: Set up a Spring Boot repository for /plumbline:task - the task policy, ArchUnit rules, SpotBugs, mutation testing, Testcontainers, a migration rollback test and an API contract test - and open it as a pull request. Run once per repository.
disable-model-invocation: true
allowed-tools: Bash(${CLAUDE_PLUGIN_ROOT}/scripts/task.sh *)
---

Set this repository up so `/plumbline:task` can check every change by itself.
A senior reviews and merges this one PR; after that, task runs need nobody.
Templates are in `${CLAUDE_PLUGIN_ROOT}/templates/task/`. Extra guidance from
the user, if any: $ARGUMENTS

1. Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh setup-begin`. If it fails, show
   the message and stop.
2. Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh init`. It copies the policy to
   `docs/standards/task-policy.conf` and the task template to `docs/tasks/`.
3. Read the build: `pom.xml` (or `build.gradle*`), the main package, the
   database (Flyway or Liquibase folder), Kafka use, springdoc, Spring Boot
   and Testcontainers versions, and the existing tests.
4. Policy. In `docs/standards/task-policy.conf`:
   - For Gradle, switch to the commented Gradle commands.
   - If there is no `mvnw`/`gradlew`, use `mvn`/`gradle`.
   - Set `migrations` to where migrations really are.
   - If `git config plumbline.branchPrefix` is set or the repository's
     branches all share a prefix (`feature/...`), set `branch_prefix` to it.
   - If the project has no Testcontainers tests and will not get any, empty
     `preflight`.
   - Without springdoc and without a committed OpenAPI file, leave `api_spec`
     empty. With a committed contract file, point `api_spec` at it.
   Leave the human_path list as it is unless a path clearly does not exist in
   this repository.
   Then merge the keys from `${CLAUDE_PLUGIN_ROOT}/templates/settings-snippet.json`
   into `.claude/settings.json` (create it if needed, keep existing keys), so
   the whole team gets the plugin when they open the repository.
5. Build file. For each plugin and library below, look up the newest stable
   release (Maven Central `maven-metadata.xml`, the Gradle Plugin Portal); if
   you cannot reach them, use the template's version. Never use a snapshot or
   release candidate unless the template says it is needed. Add what
   `maven-setup.xml` (or `gradle-setup.gradle`) shows:
   ArchUnit, SpotBugs with FindSecBugs, and pitest with the JUnit 5 plugin.
   Run SpotBugs once; put every existing finding in `spotbugs-baseline.xml`
   (one `<Match>` per class and bug pattern) so only new code is held to it. If the project already has a
   newer version of either, keep it. Add `spring-boot-testcontainers` and the
   Testcontainers modules for the database (and Kafka) if they are missing,
   using the version the Spring Boot BOM manages.
6. Tests, in the main package's test folder (replace `BASE_PACKAGE`). The
   templates are starting points: adapt their imports and annotations to the
   Spring Boot, Jackson, Testcontainers and Liquibase versions on this
   project's classpath (for example Testcontainers 1.x keeps containers in
   `org.testcontainers.containers`). They count only when step 7 passes.
   - `ArchitectureTest.java`. Then add rules for the layering the code
     already follows (for example `layeredArchitecture()` if packages are
     split by web/service/repository). Only rules the code already obeys.
   - `TestcontainersConfiguration.java` unless the project already has an
     equivalent. Keep only the containers it uses; match the production
     database version; use the import that fits its Testcontainers version.
   - With Liquibase: `LiquibaseRollbackTest.java`, with `CHANGELOG_PATH` set
     to the master changelog on the classpath (from `spring.liquibase.change-log`,
     default `db/changelog/db.changelog-master.yaml`). If existing changesets
     have no rollback and the test fails, add `@Disabled("add rollbacks for:
     <changeset ids>")` so the build passes, and list them in your report.
   - With springdoc: `OpenApiContractTest.java`, then run it once with
     `-DupdateApiContract=true` to create `src/main/resources/api/openapi.json`.
7. Run the policy's `build` command. It must pass. If an architecture rule
   fails on existing code, remove that rule and mention it in your report; do
   not change production code in this PR. If Docker is missing, say that
   integration tests need it.
8. If the repository has no Dependabot or Renovate config, add
   `.github/dependabot.yml` (GitHub) or say in your report that versions need
   a bot to stay current (Azure DevOps).
9. Run `"${CLAUDE_PLUGIN_ROOT}"/scripts/task.sh setup-finish`.

Then tell the user, in a few lines:
- the pull request link
- what was added, and any rule you removed because existing code breaks it
- next: a senior reviews and merges it; then the team writes tasks in
  `docs/tasks/<ID>/task.md` and runs `/plumbline:task <ID>`.
