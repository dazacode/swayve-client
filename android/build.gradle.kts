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
// Pin every plugin to the SDK the app compiles against.
//
// flutter_secure_storage 11 hard-codes `compileSdk = 37`, and the SDK manager
// now publishes that platform as `android-37.0` — the minor-versioned naming
// introduced alongside AGP 9. The plugin asks for the old spelling, nothing
// resolves it, and the build stops at
// "Failed to find target with hash string 'android-37'".
//
// Overriding it here rather than working around it locally, because a copied
// SDK directory would fix this machine and leave CI broken in exactly the same
// way. Nothing in the app needs API 37; this only has to agree.
subprojects {
    afterEvaluate {
        extensions.findByName("android")?.let { android ->
            val setter = android.javaClass.methods.firstOrNull {
                it.name == "setCompileSdkVersion" &&
                    it.parameterTypes.size == 1 &&
                    it.parameterTypes[0] == Int::class.java
            }
            setter?.invoke(android, 36)
        }
    }
}

// Must come after the block above: this one forces every subproject to be
// evaluated, and an afterEvaluate hook registered later would throw
// "Cannot run Project.afterEvaluate(Action) when the project is already
// evaluated".
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
