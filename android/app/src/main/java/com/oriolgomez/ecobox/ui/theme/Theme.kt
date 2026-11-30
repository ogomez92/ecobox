package com.oriolgomez.ecobox.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val Green = Color(0xFF1E5631)
private val GreenLight = Color(0xFF4C9A5E)

private val LightColors = lightColorScheme(
    primary = Green,
    secondary = GreenLight,
    tertiary = Color(0xFF7A5C2E)
)

private val DarkColors = darkColorScheme(
    primary = GreenLight,
    secondary = Green,
    tertiary = Color(0xFFD4B483)
)

@Composable
fun EcoboxTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    MaterialTheme(
        colorScheme = if (dark) DarkColors else LightColors,
        content = content
    )
}
