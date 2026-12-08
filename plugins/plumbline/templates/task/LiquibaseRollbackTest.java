package BASE_PACKAGE;

import java.sql.Connection;
import java.sql.DriverManager;
import liquibase.Contexts;
import liquibase.LabelExpression;
import liquibase.Liquibase;
import liquibase.database.Database;
import liquibase.database.DatabaseFactory;
import liquibase.database.jvm.JdbcConnection;
import liquibase.resource.ClassLoaderResourceAccessor;
import org.junit.jupiter.api.Test;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;
// Testcontainers 2.x. On 1.x: org.testcontainers.containers.PostgreSQLContainer<?>.
import org.testcontainers.postgresql.PostgreSQLContainer;

/**
 * Every changeset applies to an empty Postgres, rolls back, and applies again.
 * Added by /plumbline:task-init: a migration without a working rollback, or
 * one that does not apply on the production engine, fails the build.
 *
 * Uses Liquibase's updateTestingRollback. If your Liquibase version removed
 * this method, run the same check with CommandScope("updateTestingRollback").
 */
@Testcontainers
class LiquibaseRollbackTest {

    private static final String CHANGELOG = "CHANGELOG_PATH";

    @Container
    static final PostgreSQLContainer POSTGRES = new PostgreSQLContainer("postgres:16-alpine");

    @Test
    void everyChangesetAppliesRollsBackAndAppliesAgain() throws Exception {
        try (Connection connection = DriverManager.getConnection(
                POSTGRES.getJdbcUrl(), POSTGRES.getUsername(), POSTGRES.getPassword())) {
            Database database = DatabaseFactory.getInstance()
                    .findCorrectDatabaseImplementation(new JdbcConnection(connection));
            try (Liquibase liquibase = new Liquibase(CHANGELOG, new ClassLoaderResourceAccessor(), database)) {
                liquibase.updateTestingRollback(new Contexts(), new LabelExpression());
            }
        }
    }
}
