allprojects {
    repositories {
        google()
        mavenCentral()
    }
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
subprojects {
    // Flutter gives every plugin library a "profile" build type and copies
    // the app's shrinking setting into it. A shrunk plugin library loses its
    // own entry class, so the app no longer starts. Give the plugin
    // libraries an unshrunk "profile" build type of their own, so that
    // Flutter leaves it alone and only the app shrinks.
    plugins.withId("com.android.library") {
        extensions.configure<com.android.build.gradle.LibraryExtension> {
            if (buildTypes.findByName("profile") == null) {
                buildTypes.create("profile") {
                    isMinifyEnabled = false
                    isShrinkResources = false
                }
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
