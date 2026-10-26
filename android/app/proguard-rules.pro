# Release-only build, so these are the rules that exist for ONE build type.
#
# Pre-existing, kept first and untouched: sqlcipher's JNI classes are only
# referenced from Rust, so R8 cannot see that anything uses them.
-keep class net.sqlcipher.** { *; }
#
# The release build type runs R8: `isMinifyEnabled = true` and
# `isShrinkResources = true` (android/app/build.gradle.kts), while this file
# used to hold exactly one rule (net.sqlcipher). Everything below guards the
# keyboard path, whose failure mode is silent: the input channel never reaches
# the platform, no exception is thrown, and the field looks focused while
# nothing on screen ever opens.
#
# `io.flutter.plugin.editing.TextInputPlugin` and its `TextInputChannel`
# configuration/handler classes are reached from the generated plugin
# registrant, so R8 keeps the entry points themselves — but the editing package
# also resolves types by name and holds small helper types
# (`TextInputPlugin$InputTarget`, `TextInputPlugin$MinMax`,
# `ListenableEditingState`) that are only useful together with it. Keeping the
# two packages whole costs a negligible amount of code and removes the question
# "does the keyboard survive R8?" from every future release build.
-keep class io.flutter.plugin.editing.** { *; }
-keep class io.flutter.embedding.engine.systemchannels.** { *; }