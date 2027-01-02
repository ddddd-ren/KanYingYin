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

    if (project.name == "file_picker" &&
        providers.gradleProperty("android.builtInKotlin").orNull == "false"
    ) {
        // file_picker 在 AGP 9 下默认使用内置 Kotlin，兼容模式需补回已有插件。
        plugins.withId("com.android.library") {
            pluginManager.apply("org.jetbrains.kotlin.android")
        }
    }

    if (project.name == "flutter_volume_controller") {
        // 仅为硬编码旧 SDK 的音量插件补齐已锁生命周期依赖的编译要求。
        plugins.withId("com.android.library") {
            extensions.configure<com.android.build.api.variant.LibraryAndroidComponentsExtension>(
                "androidComponents"
            ) {
                finalizeDsl { library ->
                    library.compileSdk = 36
                }
            }
        }
    }
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
