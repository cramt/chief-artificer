plugins {
    application
    // A plugin from the Plugin Portal, so the lock covers plugin markers too.
    id("com.gradleup.shadow") version "8.3.6"
}

dependencies {
    implementation("org.apache.commons:commons-lang3:3.17.0")
}

application { mainClass = "hello.Main" }
