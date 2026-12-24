package dev.sparkcloud.spark2.core

import java.io.File

fun sampleText() = File(System.getProperty("spark.samples")!!).readText()
