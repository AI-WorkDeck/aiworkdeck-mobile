// SPDX-FileCopyrightText: 2026 北京公富信息技术有限公司 and AI WorkDeck contributors
// SPDX-License-Identifier: AGPL-3.0-or-later
package com.aiworkdeck.mobile.design

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.ui.focus.onFocusChanged
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.aiworkdeck.mobile.R
import com.aiworkdeck.mobile.model.PersonalName
import com.aiworkdeck.mobile.services.Maintenance
import com.aiworkdeck.mobile.services.ServiceLocator
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

// Shared components of the visual upgrade (spec section 2). One implementation, used by the Account sheet, the
// Assistant and, later, every other screen. Colours, type and radii only from Tk / Fonts.

/** Spec 1.3: rows are at least 52 high; Android controls keep a 48dp touch area. */
val RowMin: Dp = 52.dp
private val TouchMin: Dp = 48.dp
/** Inset of a card's content and of the hairline between its rows (spec 2.2). */
private val CardInset: Dp = Tk.Sp.s4

// MARK: - Avatar

/**
 * Initials for the avatar (spec 2.1), or null when there is no usable name (then a person glyph is drawn).
 * A Chinese name gives its last two Han characters (a two-character name both); any other name the first letters of
 * its first and last word. Phone numbers, emails and the desktop placeholder are not names ([PersonalName]).
 */
fun avatarInitials(name: String?): String? {
    val n = PersonalName.of(name)
    if (n.isEmpty()) return null
    val first = n.codePointAt(0)
    if (Character.UnicodeScript.of(first) == Character.UnicodeScript.HAN) {
        val han = n.codePoints().filter { Character.UnicodeScript.of(it) == Character.UnicodeScript.HAN }.toArray()
        return String(han, maxOf(0, han.size - 2), minOf(2, han.size))
    }
    val words = n.split(Regex("\\s+")).filter { it.isNotEmpty() }
    fun initial(w: String) = String(Character.toChars(w.codePointAt(0)))
    val out = initial(words.first()) + (if (words.size > 1) initial(words.last()) else "")
    return out.uppercase()
}

/**
 * Decoded account photos for this process, keyed by account scope + avatarUrl. Only successful decodes are cached
 * (transient offline failures retry next time) and the cache is bounded to 32 entries.
 */
private object AvatarCache {
    private const val MAX_ENTRIES = 32
    private val images = LinkedHashMap<String, ImageBitmap>(16, 0.75f, true)
    suspend fun load(scope: String, url: String): ImageBitmap? {
        val key = "$scope\u0000$url"
        synchronized(images) { images[key] }?.let { return it }
        val bytes = runCatching { ServiceLocator.backend.avatarBytes(url) }.getOrNull() ?: return null
        val image = withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap() } ?: return null
        synchronized(images) {
            images[key] = image
            while (images.size > MAX_ENTRIES) {
                val oldest = images.entries.iterator().next().key
                images.remove(oldest)
            }
        }
        return image
    }
}

/**
 * Round avatar (spec 2.1): the photo when [avatarUrl] loads; else the initials of [name] on the accent fill; else a
 * filled person glyph. Sizes in use: 30 (top bar, inside a 48dp touch area) and 64 (account header).
 */
@Composable
fun Avatar(name: String?, avatarUrl: String?, size: Dp, modifier: Modifier = Modifier, borderColor: Color? = null) {
    val url = avatarUrl?.trim()?.takeIf { it.isNotEmpty() }
    val scope = if (com.aiworkdeck.mobile.ScreenshotMode.enabled) "" else runCatching { ServiceLocator.backend.personalAccountScope().orEmpty() }.getOrDefault("")
    var image by remember(scope, url) { mutableStateOf<ImageBitmap?>(null) }
    LaunchedEffect(scope, url) { if (url != null && !com.aiworkdeck.mobile.ScreenshotMode.enabled) image = AvatarCache.load(scope, url) }
    val initials = remember(name) { avatarInitials(name) }
    Box(
        modifier.size(size).clip(CircleShape).background(Tk.L.accent)
            .then(if (borderColor != null) Modifier.border(1.dp, borderColor, CircleShape) else Modifier),
        contentAlignment = Alignment.Center,
    ) {
        val photo = image
        when {
            photo != null -> Image(photo, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            initials != null -> {
                // A fraction of the circle, not of the reader's font scale: large text must not burst the circle.
                val fontSize = with(LocalDensity.current) { (size * 0.4f).toSp() }
                Text(initials, style = Fonts.lead(FontWeight.SemiBold).copy(fontSize = fontSize, lineHeight = fontSize),
                    color = Tk.L.onAccent, maxLines = 1)
            }
            else -> Icon(painterResource(R.drawable.ic_person), contentDescription = null, tint = Tk.L.onAccent,
                modifier = Modifier.size(size * 0.6f))
        }
    }
}

// MARK: - Grouped section and rows

/** Rows of one [GroupedSection]; a hairline is drawn between consecutive rows, never after the last. */
class SectionScope internal constructor() {
    internal val rows = mutableListOf<@Composable () -> Unit>()
    fun row(content: @Composable () -> Unit) { rows += content }
}

/**
 * Spec 2.2: an optional label (small, fgFaint, inset 16, 8 above the card), a `card` with radius lg, rows separated by
 * a `rule` hairline inset 16 from the leading edge, and an optional footnote under the card. A section with no rows is
 * not drawn at all. Never a card inside a card.
 */
@Composable
fun GroupedSection(label: String? = null, footnote: String? = null, modifier: Modifier = Modifier, rows: SectionScope.() -> Unit) {
    val rowList = SectionScope().apply(rows).rows
    if (rowList.isEmpty()) return
    Column(modifier.fillMaxWidth().padding(top = Tk.Sp.s6)) {
        label?.let {
            Text(it, style = Fonts.small(), color = Tk.L.fgFaint,
                modifier = Modifier.padding(start = CardInset, end = CardInset, bottom = Tk.Sp.s2).semantics { heading() })
        }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(Tk.R.lg)).background(Tk.L.card)) {
            rowList.forEachIndexed { i, content ->
                if (i > 0) Box(Modifier.padding(start = CardInset).fillMaxWidth().height(1.dp).background(Tk.L.rule))
                content()
            }
        }
        footnote?.let {
            Text(it, style = Fonts.small(), color = Tk.L.fgFaint, modifier = Modifier.padding(start = CardInset, end = CardInset, top = Tk.Sp.s2))
        }
    }
}

/**
 * Title and value side by side when both fit. When they do not, a short value keeps its full width and the title
 * wraps; a long value (large text, long German or a long name) moves under the title instead of being cut, and only
 * then is it tail-truncated at the full row width.
 */
@Composable
private fun TitleValue(title: @Composable () -> Unit, value: @Composable () -> Unit, modifier: Modifier = Modifier) {
    val gap = with(LocalDensity.current) { Tk.Sp.s3.roundToPx() }
    Layout(contents = listOf(title, value), modifier = modifier) { (t, v), c ->
        val width = c.maxWidth
        val vMeasurable = v.firstOrNull(); val tMeasurable = t.first()
        val vWanted = vMeasurable?.maxIntrinsicWidth(Constraints.Infinity) ?: 0
        val tWanted = tMeasurable.maxIntrinsicWidth(Constraints.Infinity)
        val room = width - (if (vWanted > 0) gap else 0)
        if (vMeasurable == null || tWanted + vWanted <= room || vWanted <= room * 2 / 5) {
            val vp = vMeasurable?.measure(Constraints(maxWidth = minOf(vWanted, room)))
            val tp = tMeasurable.measure(Constraints(maxWidth = maxOf(0, room - (vp?.width ?: 0))))
            val height = maxOf(tp.height, vp?.height ?: 0)
            layout(width, height) {
                tp.placeRelative(0, (height - tp.height) / 2)
                vp?.placeRelative(width - vp.width, (height - vp.height) / 2)
            }
        } else {
            val tp = tMeasurable.measure(Constraints(maxWidth = width))
            val vp = vMeasurable.measure(Constraints(maxWidth = width))
            layout(width, tp.height + vp.height) {
                tp.placeRelative(0, 0)
                vp.placeRelative(width - vp.width, tp.height)
            }
        }
    }
}

/**
 * Spec 2.3 value / navigation row: title (lead, fg) at the leading edge, value (lead, fgMuted, one line) at the trailing
 * edge, a chevron only when [onClick] opens something. The whole row is the touch target, with a ripple.
 */
@Composable
fun ValueRow(
    title: String, value: String? = null, onClick: (() -> Unit)? = null, modifier: Modifier = Modifier,
    valueColor: Color = Tk.L.fgMuted, titleColor: Color = Tk.L.fg, chevron: Boolean = onClick != null,
) {
    Row(
        modifier.fillMaxWidth().heightIn(min = RowMin)
            .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .padding(start = CardInset, end = if (chevron) Tk.Sp.s3 else CardInset, top = Tk.Sp.s2, bottom = Tk.Sp.s2),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1),
    ) {
        TitleValue(
            title = { Text(title, style = Fonts.lead(), color = titleColor) },
            value = { if (!value.isNullOrEmpty()) Text(value, style = Fonts.tabular(Fonts.lead()), color = valueColor, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            modifier = Modifier.weight(1f),
        )
        if (chevron) Icon(painterResource(R.drawable.ic_chevron_right), contentDescription = null, tint = Tk.L.fgFaint, modifier = Modifier.size(20.dp))
    }
}

/** Spec 2.3 toggle row: title plus an optional second line (body, fgMuted), a switch tinted with the accent fill. */
@Composable
fun ToggleRow(title: String, detail: String?, checked: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier) {
    Row(
        modifier.fillMaxWidth().heightIn(min = RowMin)
            .toggleable(value = checked, role = Role.Switch, onValueChange = onChange)
            .padding(horizontal = CardInset, vertical = Tk.Sp.s3),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
            Text(title, style = Fonts.lead(), color = Tk.L.fg)
            detail?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted) }
        }
        Switch(checked = checked, onCheckedChange = null, colors = SwitchDefaults.colors(
            checkedTrackColor = Tk.L.accent, checkedThumbColor = Tk.L.onAccent, checkedBorderColor = Tk.L.accent,
            uncheckedTrackColor = Tk.L.track, uncheckedThumbColor = Tk.L.fgFaint, uncheckedBorderColor = Tk.L.ruleStrong,
        ))
    }
}

/** Spec 2.3 destructive row: the title centred in `danger`. */
@Composable
fun DestructiveRow(title: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Box(
        modifier.fillMaxWidth().heightIn(min = RowMin).clickable(role = Role.Button, onClick = onClick).padding(horizontal = CardInset),
        contentAlignment = Alignment.Center,
    ) { Text(title, style = Fonts.lead(), color = Tk.L.danger, textAlign = TextAlign.Center) }
}

// MARK: - Usage bar

/**
 * Spec 2.4: label left and "used / limit" right (body, fgMuted, tabular), then a 4dp bar with radius 2: `track` with
 * the accent fill (dark: accentText), `warning` at 90% or more. A used value above zero shows at least 2dp of fill.
 * [fraction] null draws the track only (nothing known yet).
 */
@Composable
fun UsageBar(label: String, value: String, fraction: Float?, modifier: Modifier = Modifier) {
    Column(modifier.fillMaxWidth().heightIn(min = RowMin).padding(horizontal = CardInset, vertical = Tk.Sp.s3),
        verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
        TitleValue(
            title = { Text(label, style = Fonts.body(), color = Tk.L.fgMuted) },
            value = { Text(value, style = Fonts.tabular(Fonts.body()), color = Tk.L.fgMuted, maxLines = 2, overflow = TextOverflow.Ellipsis, textAlign = TextAlign.End) },
        )
        val f = fraction?.coerceIn(0f, 1f)
        val fill = when {
            f != null && f >= 0.9f -> Tk.L.warning
            LocalNightPaper.current -> Tk.L.accentText
            else -> Tk.L.accent
        }
        BoxWithConstraints(Modifier.fillMaxWidth().height(4.dp).clip(RoundedCornerShape(2.dp)).background(Tk.L.track)) {
            if (f != null && f > 0f) {
                Box(Modifier.widthIn(min = 2.dp).size(width = maxWidth * f, height = 4.dp)
                    .clip(RoundedCornerShape(2.dp)).background(fill))
            }
        }
    }
}

/** used / limit for [UsageBar], or null when the limit is unknown or zero. */
fun usageFraction(used: Long?, limit: Long?): Float? =
    if (used == null || limit == null || limit <= 0) null else (used.toDouble() / limit).toFloat()

// MARK: - Top bar, text button, empty / gate state, status line

/**
 * Spec 2.6: a round close button at the leading edge and the inline title (lead, semibold, fg) centred. The close
 * button reads `common.close` to accessibility services. [trailing] is the slot for trailing controls; the title stays
 * centred whenever it fits between leading and trailing without overlap, otherwise fits cleanly in the remaining span.
 */
@Composable
fun SheetTopBar(title: String, onClose: (() -> Unit)?, modifier: Modifier = Modifier, leading: (@Composable () -> Unit)? = null,
                trailing: (@Composable () -> Unit)? = null, closeTag: String? = null) {
    val gap = with(LocalDensity.current) { Tk.Sp.s2.roundToPx() }
    val minHeight = with(LocalDensity.current) { 56.dp.roundToPx() }
    Layout(
        contents = listOf(
            {
                when {
                    leading != null -> leading()
                    onClose != null -> RoundIconButton(
                        R.drawable.ic_close, tr("common.close"), onClose,
                        modifier = if (closeTag != null) Modifier.testTag(closeTag) else Modifier,
                    )
                }
            },
            {
                Text(title, style = Fonts.lead(FontWeight.SemiBold), color = Tk.L.fg, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    textAlign = TextAlign.Center, modifier = Modifier.semantics { heading() })
            },
            { trailing?.invoke() },
        ),
        modifier = modifier.fillMaxWidth().padding(horizontal = Tk.Sp.s2),
    ) { (leadList, titleList, trailList), constraints ->
        val width = constraints.maxWidth
        val loose = constraints.copy(minWidth = 0, minHeight = 0)
        val lp = leadList.firstOrNull()?.measure(loose)
        val trp = trailList.firstOrNull()?.measure(loose)
        val leftBound = if (lp != null) lp.width + gap else 0
        val rightBound = width - (if (trp != null) trp.width + gap else 0)
        val avail = maxOf(0, rightBound - leftBound)
        val tp = titleList.first().measure(Constraints(minWidth = 0, maxWidth = avail, minHeight = 0, maxHeight = loose.maxHeight))
        val height = maxOf(minHeight, lp?.height ?: 0, tp.height, trp?.height ?: 0)
        val centeredX = (width - tp.width) / 2
        val titleX = if (centeredX >= leftBound && centeredX + tp.width <= rightBound) centeredX
            else leftBound + maxOf(0, (avail - tp.width) / 2)
        layout(width, height) {
            lp?.placeRelative(0, (height - lp.height) / 2)
            tp.placeRelative(titleX, (height - tp.height) / 2)
            trp?.placeRelative(width - trp.width, (height - trp.height) / 2)
        }
    }
}

/** A 36dp round icon on `raised` (dark: `surface3` so it stays distinct on scrolled `surface2` headers) inside a 48dp touch area. */
@Composable
fun RoundIconButton(icon: Int, label: String, onClick: () -> Unit, modifier: Modifier = Modifier, filled: Boolean = true) {
    val fill = when {
        !filled -> Color.Transparent
        LocalNightPaper.current -> Tk.D.surface3
        else -> Tk.L.raised
    }
    Box(modifier.size(TouchMin).clip(CircleShape).clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = label },
        contentAlignment = Alignment.Center) {
        Box(Modifier.size(36.dp).clip(CircleShape).background(fill), contentAlignment = Alignment.Center) {
            Icon(painterResource(icon), contentDescription = null, tint = Tk.L.fg, modifier = Modifier.size(20.dp))
        }
    }
}

/** Spec 2.5 text button: lead in accentText (or [color]), at least the touch height, with a ripple. */
@Composable
fun TextLinkButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true,
                   color: Color = Tk.L.accentText, small: Boolean = false, underlined: Boolean = false) {
    val base = if (small) Fonts.small() else Fonts.lead()
    val style = if (underlined) base.copy(textDecoration = androidx.compose.ui.text.style.TextDecoration.Underline) else base
    Box(modifier.heightIn(min = TouchMin).clip(RoundedCornerShape(Tk.R.sm)).clickable(enabled = enabled, role = Role.Button, onClick = onClick)
        .padding(horizontal = Tk.Sp.s2), contentAlignment = Alignment.Center) {
        Text(text, style = style, color = if (enabled) color else Tk.L.fgFaint, textAlign = TextAlign.Center)
    }
}

/**
 * Spec 2.7: a block left aligned inside the page margins: an optional title, one sentence, one primary button and
 * optionally one text button. No icon, no illustration. The caller centres it vertically.
 */
@Composable
fun GateState(title: String?, body: String, primary: Pair<String, () -> Unit>?, secondary: Pair<String, () -> Unit>? = null,
              modifier: Modifier = Modifier, busy: Boolean = false) {
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Tk.Sp.s2)) {
        title?.let { Text(it, style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.semantics { heading() }) }
        Text(body, style = if (title == null) Fonts.lead() else Fonts.body(), color = if (title == null) Tk.L.fg else Tk.L.fgMuted)
        primary?.let { (label, action) ->
            Spacer(Modifier.height(Tk.Sp.s4))
            PrimaryButton(label, onClick = action, busy = busy)
        }
        secondary?.let { (label, action) -> TextLinkButton(label, action, Modifier.align(Alignment.CenterHorizontally)) }
    }
}

/** Spec 2.8: one quiet line (small); errors in `danger` with a Retry text button beside them; never an alert. */
@Composable
fun StatusLine(text: String, modifier: Modifier = Modifier, error: Boolean = false, actions: List<Pair<String, () -> Unit>> = emptyList(),
               actionsEnabled: Boolean = true, actionTags: List<String?> = emptyList()) {
    Row(modifier.fillMaxWidth().heightIn(min = TouchMin), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s1)) {
        Text(text, style = Fonts.small(), color = if (error && !Maintenance.shared.isLine(text)) Tk.L.danger else Tk.L.fgMuted, modifier = Modifier.weight(1f, fill = false))
        actions.forEachIndexed { i, (label, action) ->
            val tag = actionTags.getOrNull(i)
            TextLinkButton(label, action, modifier = if (tag != null) Modifier.testTag(tag) else Modifier, enabled = actionsEnabled, small = true)
        }
    }
}

// MARK: - Motion (spec 1.3)

/** Motion tokens from the contract with the ease-out curve cubic-bezier(0.22, 1, 0.36, 1). */
object Motion {
    val fastMs: Int = com.aiworkdeck.contract.T.Motion.fastMs
    val baseMs: Int = com.aiworkdeck.contract.T.Motion.baseMs
    val easeOut: androidx.compose.animation.core.Easing = androidx.compose.animation.core.CubicBezierEasing(0.22f, 1f, 0.36f, 1f)
}

/** The system's "remove animations" setting: then only fades, and nothing pulses. */
@Composable
fun reduceMotion(): Boolean {
    val resolver = androidx.compose.ui.platform.LocalContext.current.contentResolver
    return remember(resolver) { android.provider.Settings.Global.getFloat(resolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f }
}

/** Something arriving (spec 1.3): gentle rise + fade in [Motion.baseMs] starting at 0.4 alpha so newly added rows never flash blank. */
@Composable
fun Modifier.arrive(enabled: Boolean = true): Modifier {
    if (!enabled) return this
    val progress = remember { androidx.compose.animation.core.Animatable(0f) }
    LaunchedEffect(Unit) { progress.animateTo(1f, androidx.compose.animation.core.tween(Motion.baseMs, easing = Motion.easeOut)) }
    val rise = if (reduceMotion()) 0f else with(LocalDensity.current) { 8.dp.toPx() }
    return this.then(Modifier.graphicsLayer { alpha = 0.4f + 0.6f * progress.value; translationY = (1f - progress.value) * rise })
}

// MARK: - Round 2: forms, choice rows, sheets, dialogs, overlays, loading

/**
 * Spec 5 (login, forms): a field on `raised`, radius md, at least 50 high, text and placeholder in lead (placeholder
 * fgFaint). A focused field gets a `ruleStrong` outline. [minLines] above 1 makes it a multi-line text box that grows.
 */
@Composable
fun FormField(
    value: String, onValueChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier,
    keyboardType: androidx.compose.ui.text.input.KeyboardType = androidx.compose.ui.text.input.KeyboardType.Text,
    secret: Boolean = false, enabled: Boolean = true, minLines: Int = 1, maxLines: Int = if (minLines > 1) Int.MAX_VALUE else 1,
    imeAction: androidx.compose.ui.text.input.ImeAction = androidx.compose.ui.text.input.ImeAction.Default,
    onFocus: () -> Unit = {},
) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(Tk.R.md)
    androidx.compose.foundation.text.BasicTextField(
        value = value, onValueChange = onValueChange, enabled = enabled,
        singleLine = maxLines == 1, minLines = minLines, maxLines = maxLines,
        textStyle = Fonts.lead().copy(color = if (enabled) Tk.L.fg else Tk.L.fgMuted),
        cursorBrush = androidx.compose.ui.graphics.SolidColor(Tk.L.accentText),
        visualTransformation = if (secret) androidx.compose.ui.text.input.PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(keyboardType = keyboardType, imeAction = imeAction),
        modifier = modifier.fillMaxWidth().heightIn(min = 50.dp).clip(shape).background(Tk.L.raised)
            .then(if (focused) Modifier.border(1.dp, Tk.L.ruleStrong, shape) else Modifier)
            .onFocusChanged { focused = it.isFocused; if (it.isFocused) onFocus() }
            .semantics { contentDescription = placeholder },
        decorationBox = { inner ->
            Box(Modifier.padding(horizontal = CardInset, vertical = 13.dp), contentAlignment = if (minLines > 1) Alignment.TopStart else Alignment.CenterStart) {
                if (value.isEmpty()) Text(placeholder, style = Fonts.lead(), color = Tk.L.fgFaint, maxLines = if (minLines > 1) Int.MAX_VALUE else 1,
                    overflow = TextOverflow.Ellipsis)
                inner()
            }
        },
    )
}

/** One option of a choice list (amounts, languages): title (lead) and a check at the trailing edge on the selected one. */
@Composable
fun CheckRow(title: String, selected: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier, enabled: Boolean = true,
             detail: String? = null) {
    Row(
        modifier.fillMaxWidth().heightIn(min = RowMin)
            .selectable(selected = selected, enabled = enabled, role = Role.RadioButton, onClick = onClick)
            .padding(horizontal = CardInset, vertical = Tk.Sp.s2),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Tk.Sp.s3),
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = Fonts.tabular(Fonts.lead()), color = if (enabled) Tk.L.fg else Tk.L.fgFaint)
            detail?.let { Text(it, style = Fonts.body(), color = Tk.L.fgMuted) }
        }
        if (selected) Icon(painterResource(R.drawable.ic_check), contentDescription = null, tint = Tk.L.accentText, modifier = Modifier.size(22.dp))
    }
}

/** A thin line where content is about to appear (spec 5.6): never a spinner alone in the middle of a screen. */
@Composable
fun LoadingLine(modifier: Modifier = Modifier) {
    androidx.compose.material3.LinearProgressIndicator(modifier.fillMaxWidth().height(2.dp).clip(RoundedCornerShape(1.dp)),
        color = Tk.L.accentText, trackColor = Tk.L.track, gapSize = 0.dp)
}

/**
 * A bottom sheet in the app's own look (spec 2.6): `page` surface with radius lg at the top, a small grabber, the
 * inline title with the round X at the leading edge, then [content]. [dismissible] false keeps it open (work in flight).
 * Clipped above the system navigation bar while sliding in/out so sheet text never crosses 3-button nav icons, while
 * an opaque nav-bar strip extends `page` seamlessly beneath the bar when resting open.
 */
@Composable
fun KitSheet(
    title: String, onDismiss: () -> Unit, modifier: Modifier = Modifier, dismissible: Boolean = true,
    trailing: (@Composable () -> Unit)? = null, content: @Composable androidx.compose.foundation.layout.ColumnScope.(close: () -> Unit) -> Unit,
) {
    val canClose by androidx.compose.runtime.rememberUpdatedState(dismissible)
    val latestDismiss by androidx.compose.runtime.rememberUpdatedState(onDismiss)
    val shown = remember { androidx.compose.animation.core.MutableTransitionState(false).apply { targetState = true } }
    LaunchedEffect(shown.currentState, shown.isIdle) {
        if (!shown.targetState && shown.isIdle && !shown.currentState) latestDismiss()
    }
    val layoutDirection = LocalLayoutDirection.current
    val close: () -> Unit = { if (canClose) shown.targetState = false }
    androidx.compose.ui.window.Dialog(
        onDismissRequest = { close() },
        properties = androidx.compose.ui.window.DialogProperties(
            usePlatformDefaultWidth = false,
            decorFitsSystemWindows = false,
            dismissOnBackPress = canClose,
            dismissOnClickOutside = false,
        ),
    ) {
        val view = androidx.compose.ui.platform.LocalView.current
        val night = com.aiworkdeck.mobile.design.systemDark()
        (view.parent as? androidx.compose.ui.window.DialogWindowProvider)?.window?.let { w ->
            w.setDimAmount(0f)
            @Suppress("DEPRECATION")
            w.statusBarColor = android.graphics.Color.TRANSPARENT
            @Suppress("DEPRECATION")
            w.navigationBarColor = android.graphics.Color.TRANSPARENT
            androidx.core.view.WindowCompat.getInsetsController(w, view).apply {
                isAppearanceLightStatusBars = !night
                isAppearanceLightNavigationBars = !night
            }
        }
        CompositionLocalProvider(LocalLayoutDirection provides layoutDirection) {
            WorkdeckTheme(dark = false) {
                Box(Modifier.fillMaxSize()) {
                    androidx.compose.animation.AnimatedVisibility(
                        visibleState = shown,
                        enter = androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(Motion.baseMs)),
                        exit = androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(Motion.baseMs)),
                    ) {
                        Box(
                            Modifier
                                .fillMaxSize()
                                .background(Color.Black.copy(alpha = 0.32f))
                                .clickable(
                                    interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                                    indication = null,
                                    onClick = close,
                                ),
                        )
                    }
                    Box(
                        Modifier
                            .fillMaxSize()
                            .windowInsetsPadding(androidx.compose.foundation.layout.WindowInsets.navigationBars)
                            .clip(androidx.compose.ui.graphics.RectangleShape),
                        contentAlignment = Alignment.BottomCenter,
                    ) {
                        androidx.compose.animation.AnimatedVisibility(
                            visibleState = shown,
                            enter = overlayEnter(),
                            exit = overlayExit(),
                        ) {
                            Column(
                                modifier
                                    .fillMaxWidth()
                                    .clip(RoundedCornerShape(topStart = Tk.R.lg, topEnd = Tk.R.lg))
                                    .background(Tk.L.page)
                                    .clickable(
                                        interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                                        indication = null,
                                        onClick = {},
                                    )
                                    .readableWidth()
                                    .imePadding(),
                            ) {
                                Box(Modifier.fillMaxWidth().padding(top = Tk.Sp.s2), contentAlignment = Alignment.Center) {
                                    Box(Modifier.size(width = 36.dp, height = 4.dp).clip(CircleShape).background(Tk.L.track))
                                }
                                SheetTopBar(title, onClose = close, trailing = trailing)
                                content(close)
                            }
                        }
                    }
                    androidx.compose.animation.AnimatedVisibility(
                        visibleState = shown,
                        enter = androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(Motion.fastMs)),
                        exit = androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(Motion.fastMs)),
                        modifier = Modifier.align(Alignment.BottomCenter),
                    ) {
                        Box(
                            Modifier
                                .fillMaxWidth()
                                .background(Tk.L.page)
                                .windowInsetsPadding(androidx.compose.foundation.layout.WindowInsets.navigationBars),
                        )
                    }
                }
            }
        }
    }
}

/**
 * A confirmation (delete account, discard, send back, accept terms): the system dialog shape, skinned with the tokens.
 * Only for true confirmations; anything that shows content is a [KitSheet] or a full-screen layer.
 * Wrapped in [WorkdeckTheme] (`dark = false`) so dialogs opened over always-dark Capture/Library still follow the phone's light/dark theme.
 */
@OptIn(androidx.compose.material3.ExperimentalMaterial3Api::class)
@Composable
fun ConfirmDialog(
    title: String, text: String?, confirm: String, onConfirm: () -> Unit, onDismiss: () -> Unit,
    dismiss: String? = tr("common.cancel"), destructive: Boolean = false, enabled: Boolean = true,
    /** A third button, before the confirming one. */
    extra: String? = null, onExtra: () -> Unit = {},
) {
    // The dialog's window takes its direction from the phone's language, not from the app's, and AlertDialog lays its parts
    // out in the window's: the same parts at the same sizes, in the app's direction.
    val direction = LocalLayoutDirection.current
    WorkdeckTheme(dark = false) {
        androidx.compose.material3.BasicAlertDialog(onDismissRequest = onDismiss) {
            CompositionLocalProvider(LocalLayoutDirection provides direction) {
                androidx.compose.material3.Surface(shape = RoundedCornerShape(Tk.R.lg), color = Tk.L.card, tonalElevation = 0.dp) {
                    Column(Modifier.padding(24.dp)) {
                        Text(title, style = Fonts.title(), color = Tk.L.fg, modifier = Modifier.padding(bottom = 16.dp))
                        if (text != null) Text(text, style = Fonts.body(), color = Tk.L.fgMuted, modifier = Modifier.weight(1f, fill = false).padding(bottom = 24.dp))
                        androidx.compose.foundation.layout.FlowRow(Modifier.align(Alignment.End), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (dismiss != null) TextLinkButton(dismiss, onDismiss, enabled = enabled, color = Tk.L.fgMuted)
                            if (extra != null) TextLinkButton(extra, onExtra, enabled = enabled, color = Tk.L.accentText)
                            TextLinkButton(confirm, onConfirm, enabled = enabled, color = if (destructive) Tk.L.danger else Tk.L.accentText)
                        }
                    }
                }
            }
        }
    }
}

/** Modal overlays arriving and leaving (matching X close icon): 100% opaque vertical slide clipped above the nav bar. */
@Composable
fun overlayEnter(): androidx.compose.animation.EnterTransition {
    return if (reduceMotion()) androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(Motion.fastMs))
    else androidx.compose.animation.slideInVertically(
        androidx.compose.animation.core.tween(Motion.baseMs, easing = Motion.easeOut)) { it }
}

@Composable
fun overlayExit(): androidx.compose.animation.ExitTransition {
    return if (reduceMotion()) androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(Motion.fastMs))
    else androidx.compose.animation.slideOutVertically(
        androidx.compose.animation.core.tween(Motion.baseMs, easing = Motion.easeOut)) { it }
}

/** A screen pushed on top of a list (a matter over the inbox, queue detail): symmetric opaque horizontal slide. */
@Composable
fun pushEnter(): androidx.compose.animation.EnterTransition {
    return if (reduceMotion()) androidx.compose.animation.fadeIn(androidx.compose.animation.core.tween(Motion.fastMs))
    else androidx.compose.animation.slideInHorizontally(
        androidx.compose.animation.core.tween(Motion.baseMs, easing = Motion.easeOut)) { it }
}

@Composable
fun pushExit(): androidx.compose.animation.ExitTransition {
    return if (reduceMotion()) androidx.compose.animation.fadeOut(androidx.compose.animation.core.tween(Motion.fastMs))
    else androidx.compose.animation.slideOutHorizontally(
        androidx.compose.animation.core.tween(Motion.baseMs, easing = Motion.easeOut)) { it }
}

/** Shows [content] with the overlay motion while [visible]; modal sheets clip above the nav bar so sliding content never overlaps 3-button icons. */
@Composable
fun OverlayHost(visible: Boolean, push: Boolean = false, content: @Composable () -> Unit) {
    androidx.compose.animation.AnimatedVisibility(
        visible = visible,
        enter = if (push) pushEnter() else overlayEnter(),
        exit = if (push) pushExit() else overlayExit(),
        modifier = Modifier.fillMaxSize()
            .then(if (push) Modifier else Modifier.windowInsetsPadding(androidx.compose.foundation.layout.WindowInsets.navigationBars))
            .clip(androidx.compose.ui.graphics.RectangleShape),
    ) { content() }
}

/**
 * A full-screen layer in its own window (top-up, Pro, pay-as-you-go: they open over other overlays). It arrives with
 * the overlay motion; [content] gets a `close` that plays the way out first and then calls [onDismiss].
 * [dismissible] false ignores Back and the system dismiss while work is in flight.
 */
@Composable
fun FullScreenLayer(onDismiss: () -> Unit, dismissible: Boolean = true, content: @Composable (close: () -> Unit) -> Unit) {
    val shown = remember { androidx.compose.animation.core.MutableTransitionState(false).apply { targetState = true } }
    val latest by androidx.compose.runtime.rememberUpdatedState(onDismiss)
    LaunchedEffect(shown.currentState, shown.isIdle) { if (!shown.targetState && shown.isIdle && !shown.currentState) latest() }
    val close: () -> Unit = { shown.targetState = false }
    androidx.compose.ui.window.Dialog(onDismissRequest = { if (dismissible) close() },
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false,
            dismissOnBackPress = dismissible, dismissOnClickOutside = false)) {
        val view = androidx.compose.ui.platform.LocalView.current
        val night = com.aiworkdeck.mobile.design.systemDark()
        (view.parent as? androidx.compose.ui.window.DialogWindowProvider)?.window?.let { w ->
            w.setDimAmount(0f)
            // The layer's own window: its navigation bar icons follow the page, as the activity's do.
            androidx.core.view.WindowCompat.getInsetsController(w, view).isAppearanceLightNavigationBars = !night
        }
        LightStatusBar()
        WorkdeckTheme(dark = false) {
            androidx.compose.animation.AnimatedVisibility(shown, enter = overlayEnter(), exit = overlayExit()) { content(close) }
        }
    }
}

/** The account avatar (30) in a 48dp touch target, at the trailing edge of a tab's top bar; opens the Account screen. */
@Composable
fun AccountAvatarButton(account: com.aiworkdeck.mobile.services.AccountUser?, onClick: () -> Unit, modifier: Modifier = Modifier, borderColor: Color? = null) {
    Box(modifier.size(TouchMin).clip(CircleShape).clickable(role = Role.Button, onClick = onClick)
        .semantics { contentDescription = tr("home.settings") }, contentAlignment = Alignment.Center) {
        Avatar(name = account?.let { a -> listOf(a.displayName, a.username).firstOrNull { PersonalName.of(it).isNotEmpty() } },
            avatarUrl = account?.avatarUrl, size = 30.dp, borderColor = borderColor)
    }
}
