# PDFBox opens pictures of one more kind with a library that Spark does not have. Their words are not in them anyway.
-dontwarn com.gemalto.jp2.**
# It makes the reader of a locked file by its class.
-keep class com.tom_roush.pdfbox.pdmodel.encryption.** { <init>(...); }
