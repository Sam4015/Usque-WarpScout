import com.android.build.api.variant.LibraryAndroidComponentsExtension

allprojects {
    repositories {
        google()
        // Maven Central rate-limits the large Robolectric native runtime artifact on hosted CI.
        // Keep this mirror restricted to that one module; Gradle dependency verification pins
        // the exact JAR and POM SHA-256 values in gradle/verification-metadata.xml.
        maven {
            name = "RobolectricNativeruntimeMirror"
            url = uri("https://maven.wso2.org/nexus/content/repositories/apache-maven-central/")
            content {
                includeModule("org.robolectric", "nativeruntime-dist-compat")
            }
        }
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
    if (name == "jni") {
        pluginManager.withPlugin("com.android.library") {
            extensions.configure<LibraryAndroidComponentsExtension> {
                // The preferences JNI plugin inherits Flutter's older NDK by
                // default. Keep its native build on Usque's pinned toolchain.
                finalizeDsl {
                    it.compileSdk = 36
                    it.ndkVersion = "29.0.14206865"
                    it.defaultConfig.ndk.abiFilters.addAll(listOf("arm64-v8a", "armeabi-v7a", "x86_64"))
                    it.externalNativeBuild.cmake.version = "3.22.1"
                }
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
