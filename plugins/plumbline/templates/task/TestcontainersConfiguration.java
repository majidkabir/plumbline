package BASE_PACKAGE;

import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.testcontainers.service.connection.ServiceConnection;
import org.springframework.context.annotation.Bean;
// Testcontainers 2.x. On 1.x the class is org.testcontainers.containers.PostgreSQLContainer<?>.
import org.testcontainers.postgresql.PostgreSQLContainer;

/**
 * Real infrastructure for integration tests, added by /plumbline:task-init.
 *
 * Use it with @SpringBootTest @Import(TestcontainersConfiguration.class).
 * Spring Boot connects to the containers by itself (@ServiceConnection), so
 * tests run against the same database engine as production, not H2.
 * Keep only the containers this service uses, with the production versions.
 */
@TestConfiguration(proxyBeanMethods = false)
public class TestcontainersConfiguration {

    @Bean
    @ServiceConnection
    PostgreSQLContainer postgres() {
        return new PostgreSQLContainer("postgres:16-alpine");
    }

    // Kafka, if the service uses it (Testcontainers 2.x):
    // @Bean
    // @ServiceConnection
    // org.testcontainers.kafka.KafkaContainer kafka() {
    //     return new org.testcontainers.kafka.KafkaContainer("apache/kafka-native:3.8.0");
    // }
}
