# Keep model classes used by Gson/serialization
-keep class com.oriolgomez.ecobox.remote.** { *; }
-keep class com.oriolgomez.ecobox.backup.** { *; }
-keep class com.oriolgomez.ecobox.effects.** { *; }
-dontwarn org.slf4j.**
-keep class com.oriolgomez.ecobox.books.** { *; }
# pdfbox-android optional JPEG2000 decoder
-dontwarn com.gemalto.jp2.**
