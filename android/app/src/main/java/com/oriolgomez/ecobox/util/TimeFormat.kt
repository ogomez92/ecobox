package com.oriolgomez.ecobox.util

import android.content.Context
import com.oriolgomez.ecobox.R
import kotlin.math.roundToInt

/** Accessibility-friendly spoken duration, e.g. "2 hours, 05 minutes 30 seconds" (iOS `formatHMS`). */
fun formatHMS(context: Context, time: Double): String {
    if (!time.isFinite() || time < 0) return context.getString(R.string.seconds_value, 0)
    val total = time.roundToInt()
    if (total == 1) return context.getString(R.string.one_second)
    if (total in 0..59) return context.getString(R.string.seconds_value, total)
    val h = total / 3600
    val m = (total % 3600) / 60
    val s = total % 60
    return if (h > 0) context.getString(R.string.hms_spoken, h, m, s)
    else context.getString(R.string.ms_spoken, m, s)
}

/** Compact visual time, e.g. "1:02:03", "5:09", "45s". */
fun formatHMSVisual(time: Double): String {
    if (!time.isFinite() || time < 0) return "0s"
    val total = time.roundToInt()
    if (total in 1..59) return "${total}s"
    val h = total / 3600
    val m = (total % 3600) / 60
    val s = total % 60
    return if (h > 0) String.format("%d:%02d:%02d", h, m, s)
    else String.format("%d:%02d", m, s)
}

/** Very compact, e.g. "3h05m" or "45m" or "12s". */
fun formatHMSCompact(time: Double): String {
    if (!time.isFinite() || time < 0) return "0s"
    val total = time.roundToInt()
    if (total == 0) return "0s"
    if (total < 60) return "${total}s"
    val h = total / 3600
    val m = (total % 3600) / 60
    return if (h > 0) String.format("%dh%02dm", h, m) else String.format("%dm", m)
}

fun formatBytes(bytes: Long): String {
    if (bytes < 1024) return "$bytes B"
    val units = listOf("KB", "MB", "GB", "TB")
    var v = bytes.toDouble()
    var i = -1
    while (v >= 1024 && i < units.size - 1) { v /= 1024; i++ }
    return String.format("%.2f %s", v, units[i])
}
