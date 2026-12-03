package BASE_PACKAGE;

import static com.tngtech.archunit.lang.syntax.ArchRuleDefinition.noClasses;
import static com.tngtech.archunit.library.GeneralCodingRules.NO_CLASSES_SHOULD_ACCESS_STANDARD_STREAMS;
import static com.tngtech.archunit.library.GeneralCodingRules.NO_CLASSES_SHOULD_USE_FIELD_INJECTION;
import static com.tngtech.archunit.library.GeneralCodingRules.NO_CLASSES_SHOULD_USE_JAVA_UTIL_LOGGING;
import static com.tngtech.archunit.library.dependencies.SlicesRuleDefinition.slices;

import com.tngtech.archunit.core.importer.ImportOption;
import com.tngtech.archunit.junit.AnalyzeClasses;
import com.tngtech.archunit.junit.ArchTest;
import com.tngtech.archunit.lang.ArchRule;
import org.springframework.stereotype.Controller;
import org.springframework.web.bind.annotation.RestController;

/**
 * Architecture rules, checked on every build. Added by /plumbline:task-init.
 *
 * These are the rules nobody has to remember in a code review: a change that
 * breaks one fails the build, and /plumbline:task cannot finish until it passes.
 * Add a rule here whenever a review comment would otherwise repeat itself.
 */
@AnalyzeClasses(packages = "BASE_PACKAGE", importOptions = ImportOption.DoNotIncludeTests.class)
class ArchitectureTest {

    /** Top-level packages under BASE_PACKAGE are modules; they must not depend on each other in a cycle. */
    @ArchTest
    static final ArchRule modules_have_no_cycles =
            slices().matching("BASE_PACKAGE.(*)..").should().beFreeOfCycles();

    /** Web layer talks to services, never straight to the database. */
    @ArchTest
    static final ArchRule controllers_do_not_use_repositories =
            noClasses().that().areAnnotatedWith(RestController.class)
                    .or().areAnnotatedWith(Controller.class)
                    .should().dependOnClassesThat()
                    .areAssignableTo(org.springframework.data.repository.Repository.class)
                    .because("controllers go through a service, which owns the transaction");

    @ArchTest
    static final ArchRule constructor_injection_only = NO_CLASSES_SHOULD_USE_FIELD_INJECTION;

    @ArchTest
    static final ArchRule no_java_util_logging = NO_CLASSES_SHOULD_USE_JAVA_UTIL_LOGGING;

    @ArchTest
    static final ArchRule no_system_out = NO_CLASSES_SHOULD_ACCESS_STANDARD_STREAMS;
}
