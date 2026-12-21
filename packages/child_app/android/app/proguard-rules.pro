# Flutter's embedding and plugins ship their own consumer rules; these cover
# the pieces R8 cannot see through reflection.
-keep class io.flutter.** { *; }
-dontwarn io.flutter.embedding.**
# Play Core is referenced by the Flutter embedding for deferred components,
# which this app does not use.
-dontwarn com.google.android.play.core.**
# flutter_local_notifications serialises notification details with Gson.
-keep class com.dexterous.** { *; }
-keep class com.google.gson.reflect.TypeToken { *; }
-keep class * extends com.google.gson.reflect.TypeToken
-keepattributes Signature
# The sg_native plugin (local) is registered by name through
# GeneratedPluginRegistrant, including in the WorkManager background engine.
-keep class com.studyguardian.sgnative.** { *; }
