allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

plugins {
    // ...

    // Add the dependency for the Google services Gradle plugin
    id("com.google.gms.google-services") version "4.3.15" apply false

}
val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}
// Some plugins (geocoding_android) still compile against Android 33, but their AndroidX libraries need 34+.
// Raise only those to 34; plugins that already set 34 or higher keep their own value.
subprojects {
    val raiseOldCompileSdk = {
        extensions.findByType(com.android.build.api.dsl.LibraryExtension::class.java)?.let { android ->
            val current = android.compileSdk
            if (current != null && current < 34) android.compileSdk = 34
        }
    }
    if (state.executed) raiseOldCompileSdk() else afterEvaluate { raiseOldCompileSdk() }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
