package com.clawbridge.mobile.ui

import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathBuilder
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp

/**
 * Official desktop client brand icons for ClawBridge Android:
 * - "antigravity" (反重力): Official Google Antigravity levitating arch glyph
 * - "codex" (Codex): Official OpenAI / Codex 6-petal Blossom knot
 * - "dsh" (DSH): Official DeepSeek whale/shark brand mark (FishLogo / OfficialBrandMark)
 *
 * All vectors use a 24dp x 24dp viewport with transparent negative-space cutouts
 * (PathFillType.EvenOdd, zero background rects, zero opaque overlay masks) so both
 * full-color rendering and monochrome BlendMode.SrcIn badge tinting stay razor-sharp.
 */
internal fun normalizeClientSource(source: String): String = when (source.trim().lowercase()) {
    "codex", "openai" -> "codex"
    "dsh", "deepseek" -> "dsh"
    else -> "antigravity"
}

/**
 * Returns a single-path 24dp x 24dp [ImageVector] for [source] suitable for any
 * `Icon(imageVector = clientBrandImageVector(source), ...)` call site (both tinted and untinted).
 */
internal fun clientBrandImageVector(source: String): ImageVector = when (normalizeClientSource(source)) {
    "codex" -> CodexBlossomImageVector
    "dsh" -> DshWhaleImageVector
    else -> AntigravitySinglePathImageVector
}

/**
 * Renders the authentic official brand mark for `"antigravity"`, `"codex"`, or `"dsh"`.
 *
 * When [tint] is [Color.Unspecified], applies each client's official Dark/Light brand styling:
 * - Antigravity: official multi-stop sunrise-orange / lime-emerald / electric-blue arch
 * - Codex: theme-aware high-contrast OpenAI indigo (`ClawColors.BadgeCodexText`)
 * - DSH: official DeepSeek whale/shark blue (`#6C8EFF` on dark surfaces, `#4D6BFE` on light surfaces)
 */
@Composable
internal fun ClientBrandIcon(
    source: String,
    modifier: Modifier = Modifier,
    tint: Color = Color.Unspecified,
    contentDescription: String? = null,
) {
    val norm = normalizeClientSource(source)
    val taggedModifier = modifier.testTag("client_brand_icon_$norm")

    when (norm) {
        "antigravity" -> {
            if (tint == Color.Unspecified) {
                Icon(
                    imageVector = AntigravityMultiColorImageVector,
                    contentDescription = contentDescription,
                    modifier = taggedModifier,
                    tint = Color.Unspecified,
                )
            } else {
                Icon(
                    imageVector = AntigravitySinglePathImageVector,
                    contentDescription = contentDescription,
                    modifier = taggedModifier,
                    tint = tint,
                )
            }
        }

        "codex" -> {
            val resolvedTint = if (tint != Color.Unspecified) tint else ClawColors.BadgeCodexText
            Icon(
                imageVector = CodexBlossomImageVector,
                contentDescription = contentDescription,
                modifier = taggedModifier,
                tint = resolvedTint,
            )
        }

        "dsh" -> {
            val resolvedTint = when {
                tint != Color.Unspecified -> tint
                ClawColors.isDark -> DshOfficialBlueDark
                else -> DshOfficialBlueLight
            }
            Icon(
                imageVector = DshWhaleImageVector,
                contentDescription = contentDescription,
                modifier = taggedModifier,
                tint = resolvedTint,
            )
        }
    }
}

private val DshOfficialBlueLight = Color(0xFF4D6BFE)
private val DshOfficialBlueDark = Color(0xFF6C8EFF)

// ─── 1. Official Google Antigravity Logo (24x24 Optically Normalized Arch) ───

private fun PathBuilder.antigravityArchNodes() {
    moveTo(20.126f, 20.793f)
    curveTo(21.243f, 21.631f, 22.918f, 21.073f, 21.382f, 19.537f)
    curveTo(16.776f, 15.071f, 17.753f, 2.788f, 12.031f, 2.788f)
    curveTo(6.308f, 2.788f, 7.285f, 15.071f, 2.679f, 19.537f)
    curveTo(1.004f, 21.212f, 2.819f, 21.631f, 3.935f, 20.793f)
    curveTo(8.262f, 17.862f, 7.983f, 12.698f, 12.031f, 12.698f)
    curveTo(16.078f, 12.698f, 15.799f, 17.862f, 20.126f, 20.793f)
    close()
}

private val AntigravitySinglePathImageVector: ImageVector by lazy {
    ImageVector.Builder(
        name = "ClientBrandAntigravity",
        defaultWidth = 24.dp,
        defaultHeight = 24.dp,
        viewportWidth = 24f,
        viewportHeight = 24f,
    ).apply {
        path(
            fill = Brush.linearGradient(
                colors = listOf(
                    Color(0xFFF76934),
                    Color(0xFF48B884),
                    Color(0xFF3789FC),
                    Color(0xFF2B7FFF),
                ),
                start = Offset(13.6f, 2.8f),
                end = Offset(10.4f, 21.2f),
            ),
            pathFillType = PathFillType.EvenOdd,
        ) {
            antigravityArchNodes()
        }
    }.build()
}

private val AntigravityMultiColorImageVector: ImageVector by lazy {
    ImageVector.Builder(
        name = "ClientBrandAntigravityMultiColor",
        defaultWidth = 24.dp,
        defaultHeight = 24.dp,
        viewportWidth = 24f,
        viewportHeight = 24f,
    ).apply {
        // Base Electric Google Blue arch
        path(
            fill = Brush.verticalGradient(
                colors = listOf(
                    Color(0xFF3D8EFF),
                    Color(0xFF2878F8),
                ),
                startY = 2.8f,
                endY = 21.2f,
            ),
            pathFillType = PathFillType.EvenOdd,
        ) {
            antigravityArchNodes()
        }
        // Upper-left warm lime-emerald glow
        path(
            fill = Brush.radialGradient(
                colors = listOf(
                    Color(0xD9A8CA44),
                    Color(0x7352B788),
                    Color.Transparent,
                ),
                center = Offset(9.4f, 4.6f),
                radius = 6.0f,
            ),
            pathFillType = PathFillType.EvenOdd,
        ) {
            antigravityArchNodes()
        }
        // Apex sunrise orange-red glow
        path(
            fill = Brush.radialGradient(
                colors = listOf(
                    Color(0xFFF76934),
                    Color(0xB3F3802D),
                    Color.Transparent,
                ),
                center = Offset(14.0f, 4.0f),
                radius = 6.4f,
            ),
            pathFillType = PathFillType.EvenOdd,
        ) {
            antigravityArchNodes()
        }
    }.build()
}

// ─── 2. Official OpenAI / Codex 6-Petal Blossom Knot (24x24) ─────────────────

private val CodexBlossomImageVector: ImageVector by lazy {
    ImageVector.Builder(
        name = "ClientBrandCodexBlossom",
        defaultWidth = 24.dp,
        defaultHeight = 24.dp,
        viewportWidth = 24f,
        viewportHeight = 24f,
    ).apply {
        path(
            fill = SolidColor(Color(0xFF4F46E5)),
            pathFillType = PathFillType.EvenOdd,
        ) {
            moveTo(9.5545f, 9.1695f)
            verticalLineTo(7.1923f)
            curveTo(9.5545f, 7.0258f, 9.6169f, 6.9008f, 9.7626f, 6.8177f)
            lineTo(13.7379f, 4.5283f)
            curveTo(14.279f, 4.2161f, 14.9242f, 4.0705f, 15.5902f, 4.0705f)
            curveTo(18.0876f, 4.0705f, 19.6695f, 6.0061f, 19.6695f, 8.0665f)
            curveTo(19.6695f, 8.2121f, 19.6695f, 8.3786f, 19.6486f, 8.5452f)
            lineTo(15.5277f, 6.1309f)
            curveTo(15.278f, 5.9852f, 15.028f, 5.9852f, 14.7784f, 6.1309f)
            lineTo(9.5545f, 9.1695f)
            close()

            moveTo(18.8368f, 16.8702f)
            verticalLineTo(12.1456f)
            curveTo(18.8368f, 11.8542f, 18.7119f, 11.6461f, 18.4622f, 11.5005f)
            lineTo(13.2383f, 8.4618f)
            lineTo(14.9449f, 7.4836f)
            curveTo(15.0905f, 7.4004f, 15.2155f, 7.4004f, 15.3611f, 7.4836f)
            lineTo(19.3364f, 9.7729f)
            curveTo(20.4812f, 10.4391f, 21.2512f, 11.8542f, 21.2512f, 13.2277f)
            curveTo(21.2512f, 14.8094f, 20.3147f, 16.2664f, 18.8368f, 16.87f)
            verticalLineTo(16.8702f)
            close()

            moveTo(8.3265f, 12.7077f)
            lineTo(6.6199f, 11.7088f)
            curveTo(6.4742f, 11.6256f, 6.4118f, 11.5006f, 6.4118f, 11.3342f)
            verticalLineTo(6.7554f)
            curveTo(6.4118f, 4.5285f, 8.1184f, 2.8426f, 10.4286f, 2.8426f)
            curveTo(11.3029f, 2.8426f, 12.1144f, 3.134f, 12.8014f, 3.6543f)
            lineTo(8.7013f, 6.027f)
            curveTo(8.4516f, 6.1727f, 8.3267f, 6.3808f, 8.3267f, 6.6722f)
            verticalLineTo(12.7078f)
            lineTo(8.3265f, 12.7077f)
            close()

            moveTo(12f, 14.8306f)
            lineTo(9.5545f, 13.457f)
            verticalLineTo(10.5432f)
            lineTo(12f, 9.1697f)
            lineTo(14.4453f, 10.5432f)
            verticalLineTo(13.457f)
            lineTo(12f, 14.8306f)
            close()

            moveTo(13.5714f, 21.1577f)
            curveTo(12.6971f, 21.1577f, 11.8856f, 20.8663f, 11.1986f, 20.3459f)
            lineTo(15.2986f, 17.9732f)
            curveTo(15.5484f, 17.8276f, 15.6733f, 17.6195f, 15.6733f, 17.328f)
            verticalLineTo(11.2924f)
            lineTo(17.4008f, 12.2913f)
            curveTo(17.5465f, 12.3744f, 17.609f, 12.4994f, 17.609f, 12.666f)
            verticalLineTo(17.2446f)
            curveTo(17.609f, 19.4715f, 15.8814f, 21.1575f, 13.5714f, 21.1575f)
            verticalLineTo(21.1577f)
            close()

            moveTo(8.6387f, 16.5165f)
            lineTo(4.6634f, 14.2271f)
            curveTo(3.5186f, 13.5611f, 2.7486f, 12.1458f, 2.7486f, 10.7723f)
            curveTo(2.7486f, 9.1697f, 3.706f, 7.7336f, 5.1836f, 7.13f)
            verticalLineTo(11.8752f)
            curveTo(5.1836f, 12.1668f, 5.3086f, 12.3749f, 5.5583f, 12.5205f)
            lineTo(10.7615f, 15.5382f)
            lineTo(9.0549f, 16.5165f)
            curveTo(8.9092f, 16.5996f, 8.7843f, 16.5996f, 8.6387f, 16.5165f)
            close()

            moveTo(8.4099f, 19.9297f)
            curveTo(6.058f, 19.9297f, 4.3305f, 18.1607f, 4.3305f, 15.9753f)
            curveTo(4.3305f, 15.8088f, 4.3514f, 15.6422f, 4.3721f, 15.4757f)
            lineTo(8.4721f, 17.8484f)
            curveTo(8.7218f, 17.9941f, 8.9717f, 17.9941f, 9.2214f, 17.8484f)
            lineTo(14.4453f, 14.8307f)
            verticalLineTo(16.8079f)
            curveTo(14.4453f, 16.9745f, 14.3829f, 17.0994f, 14.2372f, 17.1826f)
            lineTo(10.262f, 19.472f)
            curveTo(9.7208f, 19.7841f, 9.0756f, 19.9297f, 8.4097f, 19.9297f)
            horizontalLineTo(8.4099f)
            close()

            moveTo(13.5714f, 22.4063f)
            curveTo(16.0897f, 22.4063f, 18.1917f, 20.6165f, 18.6705f, 18.2438f)
            curveTo(21.0014f, 17.6402f, 22.5f, 15.4549f, 22.5f, 13.228f)
            curveTo(22.5f, 11.7711f, 21.8757f, 10.3558f, 20.7518f, 9.336f)
            curveTo(20.8558f, 8.8989f, 20.9183f, 8.4618f, 20.9183f, 8.0249f)
            curveTo(20.9183f, 5.0488f, 18.504f, 2.8217f, 15.715f, 2.8217f)
            curveTo(15.1532f, 2.8217f, 14.6121f, 2.9048f, 14.0709f, 3.0922f)
            curveTo(13.1342f, 2.1765f, 11.8439f, 1.5937f, 10.4286f, 1.5937f)
            curveTo(7.9103f, 1.5937f, 5.8083f, 3.3835f, 5.3295f, 5.7562f)
            curveTo(2.9985f, 6.3599f, 1.5f, 8.5452f, 1.5f, 10.772f)
            curveTo(1.5f, 12.229f, 2.1243f, 13.6442f, 3.2482f, 14.664f)
            curveTo(3.1442f, 15.1011f, 3.0817f, 15.5382f, 3.0817f, 15.9751f)
            curveTo(3.0817f, 18.9513f, 5.496f, 21.1784f, 8.2849f, 21.1784f)
            curveTo(8.8468f, 21.1784f, 9.3879f, 21.0952f, 9.9291f, 20.9078f)
            curveTo(10.8656f, 21.8235f, 12.156f, 22.4063f, 13.5714f, 22.4063f)
            close()
        }
    }.build()
}

// ─── 3. Official DeepSeek / DSH Whale-Shark Mark (FISH_LOGO_PATH, 24x24) ─────

private val DshWhaleImageVector: ImageVector by lazy {
    ImageVector.Builder(
        name = "ClientBrandDshWhale",
        defaultWidth = 24.dp,
        defaultHeight = 24.dp,
        viewportWidth = 24f,
        viewportHeight = 24f,
    ).apply {
        path(
            fill = SolidColor(DshOfficialBlueLight),
            pathFillType = PathFillType.EvenOdd,
        ) {
            // Outer silhouette (dorsal fin, forked tail fluke, rounded head, pectoral flipper)
            moveTo(22.769f, 5.264f)
            curveTo(22.536f, 5.15f, 22.436f, 5.367f, 22.299f, 5.478f)
            curveTo(22.253f, 5.513f, 22.213f, 5.56f, 22.174f, 5.603f)
            curveTo(21.833f, 5.966f, 21.435f, 6.205f, 20.916f, 6.177f)
            curveTo(20.156f, 6.134f, 19.507f, 6.373f, 18.933f, 6.954f)
            curveTo(18.811f, 6.238f, 18.406f, 5.81f, 17.789f, 5.535f)
            curveTo(17.467f, 5.393f, 17.141f, 5.25f, 16.914f, 4.94f)
            curveTo(16.757f, 4.719f, 16.714f, 4.473f, 16.635f, 4.23f)
            curveTo(16.584f, 4.084f, 16.534f, 3.934f, 16.366f, 3.909f)
            curveTo(16.183f, 3.88f, 16.111f, 4.034f, 16.04f, 4.162f)
            curveTo(15.753f, 4.686f, 15.642f, 5.264f, 15.652f, 5.849f)
            curveTo(15.678f, 7.165f, 16.233f, 8.214f, 17.338f, 8.959f)
            curveTo(17.463f, 9.045f, 17.495f, 9.13f, 17.456f, 9.255f)
            curveTo(17.38f, 9.512f, 17.291f, 9.761f, 17.212f, 10.018f)
            curveTo(17.162f, 10.182f, 17.087f, 10.218f, 16.911f, 10.147f)
            curveTo(16.305f, 9.894f, 15.782f, 9.519f, 15.319f, 9.066f)
            curveTo(14.534f, 8.307f, 13.824f, 7.468f, 12.938f, 6.812f)
            curveTo(12.73f, 6.658f, 12.522f, 6.516f, 12.307f, 6.38f)
            curveTo(11.404f, 5.503f, 12.425f, 4.782f, 12.662f, 4.697f)
            curveTo(12.909f, 4.608f, 12.748f, 4.301f, 11.949f, 4.304f)
            curveTo(11.149f, 4.308f, 10.418f, 4.576f, 9.485f, 4.932f)
            curveTo(9.349f, 4.986f, 9.206f, 5.025f, 9.059f, 5.057f)
            curveTo(8.213f, 4.897f, 7.334f, 4.861f, 6.417f, 4.965f)
            curveTo(4.689f, 5.157f, 3.308f, 5.974f, 2.294f, 7.369f)
            curveTo(1.075f, 9.045f, 0.788f, 10.949f, 1.139f, 12.936f)
            curveTo(1.508f, 15.029f, 2.577f, 16.763f, 4.219f, 18.118f)
            curveTo(5.922f, 19.523f, 7.883f, 20.211f, 10.12f, 20.079f)
            curveTo(11.479f, 20.001f, 12.992f, 19.819f, 14.699f, 18.375f)
            curveTo(15.129f, 18.589f, 15.581f, 18.674f, 16.33f, 18.739f)
            curveTo(16.907f, 18.792f, 17.463f, 18.71f, 17.893f, 18.621f)
            curveTo(18.567f, 18.478f, 18.52f, 17.854f, 18.277f, 17.74f)
            curveTo(16.301f, 16.82f, 16.735f, 17.194f, 16.341f, 16.891f)
            curveTo(17.344f, 15.703f, 18.878f, 13.593f, 19.351f, 10.719f)
            curveTo(19.397f, 10.401f, 19.457f, 9.954f, 19.449f, 9.697f)
            curveTo(19.446f, 9.541f, 19.482f, 9.48f, 19.661f, 9.462f)
            curveTo(20.156f, 9.405f, 20.636f, 9.269f, 21.077f, 9.027f)
            curveTo(22.357f, 8.328f, 22.874f, 7.179f, 22.995f, 5.803f)
            curveTo(23.013f, 5.592f, 22.991f, 5.375f, 22.769f, 5.264f)
            close()

            // Belly negative-space cutout
            moveTo(11.615f, 17.654f)
            curveTo(9.701f, 16.149f, 8.772f, 15.654f, 8.389f, 15.675f)
            curveTo(8.03f, 15.696f, 8.095f, 16.107f, 8.173f, 16.374f)
            curveTo(8.256f, 16.638f, 8.363f, 16.82f, 8.514f, 17.052f)
            curveTo(8.618f, 17.205f, 8.69f, 17.433f, 8.41f, 17.605f)
            curveTo(7.793f, 17.986f, 6.721f, 17.477f, 6.671f, 17.451f)
            curveTo(5.423f, 16.717f, 4.38f, 15.747f, 3.645f, 14.42f)
            curveTo(2.935f, 13.143f, 2.523f, 11.773f, 2.455f, 10.312f)
            curveTo(2.437f, 9.959f, 2.541f, 9.834f, 2.892f, 9.77f)
            curveTo(3.355f, 9.684f, 3.832f, 9.666f, 4.294f, 9.734f)
            curveTo(6.248f, 10.019f, 7.911f, 10.893f, 9.306f, 12.277f)
            curveTo(10.102f, 13.065f, 10.704f, 14.007f, 11.324f, 14.927f)
            curveTo(11.984f, 15.904f, 12.694f, 16.835f, 13.598f, 17.598f)
            curveTo(13.917f, 17.866f, 14.171f, 18.069f, 14.415f, 18.219f)
            curveTo(13.68f, 18.301f, 12.454f, 18.319f, 11.615f, 17.655f)
            lineTo(11.615f, 17.654f)
            close()

            // Eye glint / pupil negative-space cutout
            moveTo(12.533f, 11.752f)
            curveTo(12.533f, 11.595f, 12.658f, 11.47f, 12.816f, 11.47f)
            curveTo(12.852f, 11.47f, 12.884f, 11.477f, 12.913f, 11.488f)
            curveTo(12.952f, 11.502f, 12.988f, 11.523f, 13.017f, 11.555f)
            curveTo(13.067f, 11.605f, 13.096f, 11.677f, 13.096f, 11.752f)
            curveTo(13.096f, 11.908f, 12.97f, 12.033f, 12.813f, 12.033f)
            curveTo(12.655f, 12.033f, 12.533f, 11.908f, 12.533f, 11.752f)
            close()

            // Eye crescent negative-space cutout
            moveTo(15.383f, 13.214f)
            curveTo(15.2f, 13.289f, 15.017f, 13.353f, 14.842f, 13.36f)
            curveTo(14.569f, 13.374f, 14.272f, 13.263f, 14.11f, 13.128f)
            curveTo(13.859f, 12.918f, 13.68f, 12.8f, 13.605f, 12.433f)
            curveTo(13.573f, 12.276f, 13.591f, 12.033f, 13.619f, 11.894f)
            curveTo(13.684f, 11.594f, 13.612f, 11.402f, 13.401f, 11.227f)
            curveTo(13.229f, 11.085f, 13.01f, 11.045f, 12.769f, 11.045f)
            curveTo(12.68f, 11.045f, 12.597f, 11.006f, 12.536f, 10.974f)
            curveTo(12.436f, 10.924f, 12.353f, 10.799f, 12.432f, 10.646f)
            curveTo(12.457f, 10.596f, 12.579f, 10.475f, 12.608f, 10.454f)
            curveTo(12.934f, 10.268f, 13.31f, 10.329f, 13.658f, 10.468f)
            curveTo(13.981f, 10.6f, 14.225f, 10.842f, 14.576f, 11.185f)
            curveTo(14.935f, 11.598f, 14.999f, 11.712f, 15.204f, 12.023f)
            curveTo(15.365f, 12.266f, 15.512f, 12.515f, 15.613f, 12.8f)
            curveTo(15.673f, 12.978f, 15.595f, 13.124f, 15.383f, 13.214f)
            close()
        }
    }.build()
}
