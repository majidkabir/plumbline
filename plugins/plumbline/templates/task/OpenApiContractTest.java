package BASE_PACKAGE;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.nio.file.Files;
import java.nio.file.Path;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.context.annotation.Import;
import org.springframework.test.web.servlet.MockMvc;

/**
 * Keeps the committed API contract equal to what the code serves. Added by
 * /plumbline:task-init for code-first (springdoc) services.
 *
 * When a task changes the API on purpose, refresh the contract with
 *   ./mvnw test -Dtest=OpenApiContractTest -DupdateApiContract=true
 * and commit it. /plumbline:task then compares it with the default branch's
 * contract and flags backward-incompatible changes for a senior.
 */
@SpringBootTest
@AutoConfigureMockMvc
@Import(TestcontainersConfiguration.class)
class OpenApiContractTest {

    private static final Path CONTRACT = Path.of("src/main/resources/api/openapi.json");

    @Autowired
    private MockMvc mvc;

    @Autowired
    private ObjectMapper json;

    @Test
    void servedApiMatchesCommittedContract() throws Exception {
        String served = mvc.perform(get("/v3/api-docs")).andReturn().getResponse().getContentAsString();
        JsonNode actual = json.readTree(served);

        if (Boolean.getBoolean("updateApiContract")) {
            Files.createDirectories(CONTRACT.getParent());
            Files.writeString(CONTRACT, json.writerWithDefaultPrettyPrinter().writeValueAsString(actual) + "\n");
        }

        assertThat(Files.exists(CONTRACT))
                .as("no committed contract; run this test with -DupdateApiContract=true")
                .isTrue();
        assertThat(actual)
                .as("the API changed; refresh the contract with -DupdateApiContract=true and commit it")
                .isEqualTo(json.readTree(Files.readString(CONTRACT)));
    }
}
