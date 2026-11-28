package com.pusharmor.app.ui

import android.content.Intent
import android.net.Uri
import android.provider.Settings as SysSettings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.ui.graphics.lerp
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.RadioButton
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.toMutableStateList
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.role
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.layout.Layout
import androidx.compose.foundation.BorderStroke
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.material3.LocalTextStyle
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.PackageManagerCompat
import androidx.core.content.IntentCompat
import com.pusharmor.app.BuildConfig
import com.pusharmor.app.R
import com.pusharmor.app.ScreenshotMode
import com.pusharmor.app.data.Settings
import com.pusharmor.app.notify.AppEffects
import com.pusharmor.app.notify.HistoryFilter
import com.pusharmor.app.notify.Notifier
import com.pusharmor.app.notify.PeerStatus
import com.pusharmor.app.notify.Policy
import com.pusharmor.app.notify.peerStatusLabel
import com.pusharmor.app.push.UnifiedPushSupport
import com.pusharmor.app.session.Session
import com.pusharmor.app.ui.theme.EmptyState
import com.pusharmor.app.ui.theme.FingerprintText
import com.pusharmor.app.ui.theme.GreenButton
import com.pusharmor.app.ui.theme.GroupedList
import com.pusharmor.app.ui.theme.IconTile
import com.pusharmor.app.ui.theme.LocalPaExtra
import com.pusharmor.app.ui.theme.MessagesIllustration
import com.pusharmor.app.ui.theme.MiddleEllipsisText
import com.pusharmor.app.ui.theme.PaIcons
import com.pusharmor.app.ui.theme.PaTopBar
import com.pusharmor.app.ui.theme.TonalGreenButton
import com.pusharmor.app.ui.theme.softGreenFill
import com.pusharmor.app.ui.theme.softGreenText
import com.pusharmor.app.ui.theme.SectionHeader
import com.pusharmor.app.ui.theme.ThemePref
import com.pusharmor.app.ui.theme.StatusLine
import com.pusharmor.app.ui.theme.groupItem
import com.pusharmor.protocol.ContentType
import com.pusharmor.protocol.Countdown
import com.pusharmor.protocol.DeviceName
import com.pusharmor.protocol.PairDecide
import com.pusharmor.protocol.PairRole
import com.pusharmor.protocol.PairState
import com.pusharmor.protocol.Peer
import com.pusharmor.protocol.SizeCap
import com.pusharmor.protocol.engine.PairingEngine
import com.pusharmor.protocol.engine.PairingRow
import com.pusharmor.store.toRow
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

internal fun label(p: Peer) = UiText.peerLabel(p.name, p.platform)

/** Peers other than self; none until self is known, so the own device never shows as a peer. */
internal fun others(peers: List<Peer>, selfId: String?): List<Peer> = if (selfId == null) emptyList() else peers.filter { it.id != selfId }

/**
 * A device this device rejected, with no pairing open (also one that was pinned, as after Codes differ or Reject on a
 * row that asked to pair again): gone from the list, in the Rejected devices section, until a new pairing starts.
 */
internal fun rejectedHidden(p: Peer, pairing: Set<String>): Boolean = p.deniedByMe && !p.removed && p.id !in pairing

/** The Devices list: a removed device only while it is still pinned or pairing, and no rejected device. */
internal fun devicesShown(others: List<Peer>, pairing: Set<String>): List<Peer> =
    others.filter { !(it.removed && !it.pinned && it.id !in pairing) && !rejectedHidden(it, pairing) }

/** The devices a shown name must differ from (send chips, share targets, notifications, shortcuts): the ones the Devices list shows. */
internal fun listedPeers(peers: List<Peer>, selfId: String?, pairing: Set<String>): List<Peer> = devicesShown(others(peers, selfId), pairing)

/** The devices a History name must differ from: the ones History names (each row's sender, and the devices a sent row went to), and every paired device. */
internal fun historyPeers(peers: List<Peer>, selfId: String?, rows: List<com.pusharmor.store.HistoryEntity>): List<Peer> {
    val ids = rows.flatMap { listOfNotNull(it.peerId) + it.toRow().results.keys }.toSet()
    return peers.filter { it.id != selfId && (it.id in ids || pairedForName(it)) }
}

/** A paired device for the name ID rule: not removed, not rejected, and not waiting to pair. */
internal fun pairedForName(p: Peer): Boolean = !p.removed && !p.deniedByMe && !waitingToPair(p)

/** The Rejected devices section: the rejected devices the Devices list leaves out; Pair on one ends the rejection. */
internal fun devicesRejected(others: List<Peer>, pairing: Set<String>): List<Peer> = others.filter { rejectedHidden(it, pairing) }

/** Waiting to pair: a device not paired here, or one whose pairing is only half done (the other side has not confirmed or rejected it). */
internal fun waitingToPair(p: Peer): Boolean = !p.pinned || p.waiting || p.notPairedOnPeer || p.declined

/** The Rejected devices section header, with its count. */
internal fun rejectedHeader(n: Int): String = "Rejected devices ($n)"

internal fun platformIcon(platform: String): ImageVector = when (platform) {
    "chrome" -> PaIcons.Laptop
    "cli" -> PaIcons.Terminal
    "firefox" -> PaIcons.Desktop
    "android", "ios" -> PaIcons.Smartphone
    else -> PaIcons.Devices
}

/** Send scrolls when the area above Send cannot hold the chips, the caption rows, and a field of [fieldMinPx]. */
internal fun sendScrolls(areaPx: Int, chipsPx: Int, extrasPx: Int, fieldMinPx: Int): Boolean =
    areaPx > 0 && areaPx < chipsPx + extrasPx + fieldMinPx

/** Scroll the Peers list to the top when a pairing card is added, unless a highlight scroll is still due. */
internal fun pairingScrollTop(before: Int, after: Int, aiming: Boolean): Boolean = !aiming && after > before

/** The Devices screen while open: one relay server check at open, then a 30 s tick for the countdown text only. */
internal suspend fun devicesScreenOpen(vm: AppViewModel, tick: suspend (Long) -> Unit = { delay(it) }, onTick: () -> Unit) {
    vm.onPeersOpen()
    while (true) { tick(30_000); onTick() }
}

/** Peers screen (section 8): banners, pairing cards, This device, the peer group. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PeersScreen(vm: AppViewModel, onChoosePush: () -> Unit = {}, onSend: () -> Unit = {}) {
    val peers by vm.peers.collectAsState()
    val rows by vm.pairings.collectAsState()
    val highlight by vm.highlight.collectAsState()
    val prefs by vm.prefs.collectAsState()
    val refreshing by vm.refreshing.collectAsState()
    var now by remember { mutableStateOf(System.currentTimeMillis()) }
    // Saved, so both dialogs stay open through a rotation; the device by its id.
    var confirmRemove by rememberSaveable { mutableStateOf<String?>(null) }
    var confirmDelete by rememberSaveable { mutableStateOf<String?>(null) }
    var pairHowTo by rememberSaveable { mutableStateOf(false) }
    var rejectedOpen by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { devicesScreenOpen(vm) { now = System.currentTimeMillis() } }
    val me by vm.self.collectAsState()
    // No paired device: the first-pair steps and the Waiting to pair row (was a screen in place of the tabs).
    val firstDevice = me != null && UiText.noPairedDevice(others(peers, me?.id))
    val pairingIds = rows.map { it.peerId }.toSet()
    val list = devicesShown(others(peers, me?.id), pairingIds)
    // Each section is in alphabetical order of the shown name.
    val pairing = UiText.sortedByName(list.filter { p -> rows.any { it.peerId == p.id } }, ::label)
    val plain = list.filter { p -> rows.none { it.peerId == p.id } }
    val waiting = UiText.sortedByName(plain.filter(::waitingToPair), ::label)
    val paired = UiText.sortedByName(plain.filterNot(::waitingToPair), ::label)
    val rejected = UiText.sortedByName(devicesRejected(others(peers, me?.id), pairingIds), ::label)
    val lastRefresh = prefs?.get(Settings.K.LAST_REFRESH) ?: 0
    val canRefresh = now - lastRefresh >= Session.REFRESH_GREY_MS
    // Refresh turns on again when its grey time ends.
    LaunchedEffect(lastRefresh) {
        val left = lastRefresh + Session.REFRESH_GREY_MS - System.currentTimeMillis()
        if (left > 0) { delay(left); now = System.currentTimeMillis() }
    }
    val state = rememberLazyListState()
    // The highlight scrolls once per visit; leaving the screen clears it.
    var aimed by remember { mutableStateOf<String?>(null) }
    DisposableEffect(Unit) { onDispose { vm.highlight.value = null } }
    // Item order: banners, [steps], [pairing header, cards], [waiting header, rows], [paired header, rows].
    LaunchedEffect(highlight, list.size) {
        highlight?.takeIf { it != aimed }?.let { h ->
            var base = 1 + (if (firstDevice) 1 else 0)
            var idx: Int? = null
            for (section in listOf(pairing, waiting, paired)) {
                if (section.isEmpty()) continue
                val i = section.indexOfFirst { it.id == h }
                if (i >= 0) { idx = base + 1 + i; break }
                base += 1 + section.size
            }
            idx?.let { state.animateScrollToItem(it); aimed = h }
        }
    }
    // A pairing card that appears goes in at the top; show it rather than keep the old anchor.
    var shownPairing by remember { mutableIntStateOf(pairing.size) }
    LaunchedEffect(pairing.size) {
        if (pairingScrollTop(shownPairing, pairing.size, aiming = highlight != null && highlight != aimed)) state.scrollToItem(0)
        shownPairing = pairing.size
    }
    // Pair a new device is a floating button, so it stays in reach however long the list is.
    // Its measured height, as it grows with the font size; the list keeps its last row clear of it.
    val density = LocalDensity.current
    var fabH by remember { mutableStateOf(FAB_SPACE - 16.dp) }
    Scaffold(containerColor = MaterialTheme.colorScheme.background, contentWindowInsets = WindowInsets(0), topBar = {
        PaTopBar("Devices", actions = {
            IconButton(onClick = { vm.refresh() }, enabled = canRefresh && !refreshing) { Icon(PaIcons.Refresh, "Refresh") }
        })
    }, floatingActionButton = {
        ExtendedFloatingActionButton(onClick = { pairHowTo = true }, modifier = Modifier.onSizeChanged { fabH = with(density) { it.height.toDp() } },
            icon = { Icon(PaIcons.Add, null) }, text = { Text("Pair a new device") })
    }) { inner ->
        // The first banner card keeps the same gap under the top bar as the cards on the other tabs.
        // The bottom padding keeps the last row clear of the floating button.
        // Pull down to refresh; the indicator also shows while the Refresh button runs.
        PullToRefreshBox(refreshing, onRefresh = { if (canRefresh) vm.refresh() }, modifier = Modifier.padding(inner).fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize(), state = state, contentPadding = PaddingValues(top = 8.dp, bottom = fabH + 16.dp + 16.dp)) {
                // The refresh step, under the pull indicator.
                if (refreshing) item(key = "refreshing") {
                    Text(UiText.UPDATING_DEVICES, Modifier.fillMaxWidth().padding(top = 56.dp, bottom = 8.dp), style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                }
                item(key = "banners") {
                    Column(Modifier.padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Banners(vm, prefs, onChoosePush)
                    }
                }
                if (firstDevice) item(key = "steps") {
                    Column { SectionHeader(UiText.FIRST_DEVICE_TITLE); FirstDeviceSteps() }
                }
                // Sections in order, each only when it has a device: Pairing, Waiting to pair, Paired devices, then Rejected devices.
                if (pairing.isNotEmpty()) {
                    item(key = "pairing-header") { SectionHeader("Pairing") }
                    itemsIndexed(pairing, key = { _, p -> "pair-" + p.id }) { i, p ->
                        val row = rows.first { it.peerId == p.id }
                        PairingCard(vm, p, row, now, Modifier.padding(top = if (i > 0) 12.dp else 0.dp))
                    }
                }
                if (waiting.isNotEmpty()) {
                    item(key = "waiting-header") { SectionHeader("Waiting to pair") }
                    itemsIndexed(waiting, key = { _, p -> p.id }) { i, p ->
                        PeerRow(vm, p, now, p.id == highlight, me?.id, Modifier.padding(top = if (i > 0) 2.dp else 0.dp).groupItem(i, waiting.size), onDelete = { confirmDelete = p.id }) { confirmRemove = p.id }
                    }
                } else if (pairing.isEmpty() && firstDevice) {
                    item(key = "waiting-header") { SectionHeader("Waiting to pair") }
                    item(key = "waiting") {
                        ListItem(modifier = Modifier.padding(horizontal = 16.dp), colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                            leadingContent = { CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 3.dp) },
                            headlineContent = { Text(UiText.FIRST_DEVICE_WAITING, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant) })
                    }
                }
                if (paired.isNotEmpty()) {
                    item(key = "peers-header") { SectionHeader("Paired devices") }
                    itemsIndexed(paired, key = { _, p -> p.id }) { i, p ->
                        PeerRow(vm, p, now, p.id == highlight, me?.id, Modifier.padding(top = if (i > 0) 2.dp else 0.dp).groupItem(i, paired.size), onSend = onSend, onDelete = { confirmDelete = p.id }) { confirmRemove = p.id }
                    }
                }
                // Collapsed at the bottom; Pair on a row ends the rejection and starts pairing.
                if (rejected.isNotEmpty()) {
                    item(key = "rejected-header") {
                        Row(Modifier.fillMaxWidth().clickable(role = Role.Button) { rejectedOpen = !rejectedOpen }
                            .semantics { stateDescription = if (rejectedOpen) "Expanded" else "Collapsed" }, verticalAlignment = Alignment.CenterVertically) {
                            SectionHeader(rejectedHeader(rejected.size), Modifier.weight(1f))
                            Icon(if (rejectedOpen) PaIcons.ExpandLess else PaIcons.ExpandMore, null, Modifier.padding(end = 16.dp, top = 12.dp), tint = MaterialTheme.colorScheme.primary)
                        }
                    }
                    if (rejectedOpen) itemsIndexed(rejected, key = { _, p -> "rejected-" + p.id }) { i, p ->
                        PeerRow(vm, p, now, false, me?.id, Modifier.padding(top = if (i > 0) 2.dp else 0.dp).groupItem(i, rejected.size), rejected = true,
                            onDelete = { confirmDelete = p.id }) { confirmRemove = p.id }
                    }
                }
            }
        }
    }
    peers.firstOrNull { it.id == confirmRemove }?.let { p ->
        val x = label(p)
        AlertDialog(onDismissRequest = { confirmRemove = null }, title = { Text("Remove device?") },
            text = { Text(UiText.removeDeviceBody(x)) },
            confirmButton = { TextButton(onClick = { vm.remove(p.id); confirmRemove = null }) { Text("Remove") } },
            dismissButton = { TextButton(onClick = { confirmRemove = null }) { Text("Cancel") } })
    }
    peers.firstOrNull { it.id == confirmDelete }?.let { p ->
        val x = label(p)
        AlertDialog(onDismissRequest = { confirmDelete = null }, title = { Text(UiText.deleteDeviceTitle(x)) },
            text = { Text(UiText.deleteDeviceBody(x)) },
            confirmButton = { TextButton(onClick = { vm.localDelete(p.id); confirmDelete = null }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { confirmDelete = null }) { Text("Cancel") } })
    }
    if (pairHowTo) AlertDialog(onDismissRequest = { pairHowTo = false }, title = { Text("Pair a new device") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                UiText.numbered(UiText.PAIR_HOWTO_STEPS).forEach { Text(it, style = MaterialTheme.typography.bodyLarge) }
            }
        },
        confirmButton = { TextButton(onClick = { pairHowTo = false }) { Text("OK") } })
}

/** Height of the Devices floating button with its margin, kept clear by the list and the snackbar. */
internal val FAB_SPACE = 72.dp

/** First-device steps: one card, a filled numbered circle per step, dividers between the steps, as on iOS. */
@Composable
internal fun FirstDeviceSteps(modifier: Modifier = Modifier) {
    val cs = MaterialTheme.colorScheme
    val ex = LocalPaExtra.current
    Card(modifier.padding(horizontal = 16.dp).fillMaxWidth(), shape = RoundedCornerShape(20.dp),
        colors = CardDefaults.cardColors(containerColor = ex.tile), border = androidx.compose.foundation.BorderStroke(1.dp, ex.cardEdge)) {
        UiText.FIRST_DEVICE_STEPS.forEachIndexed { i, t ->
            if (i > 0) HorizontalDivider(Modifier.padding(start = 56.dp), color = cs.outlineVariant)
            ListItem(colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                leadingContent = {
                    Box(Modifier.size(28.dp).clip(CircleShape).background(cs.primary), Alignment.Center) {
                        Text("${i + 1}", color = cs.onPrimary, style = MaterialTheme.typography.labelLarge)
                    }
                },
                headlineContent = { Text(t, style = MaterialTheme.typography.bodyLarge) })
        }
    }
}

/**
 * This device's name, renamed in place: the pencil turns the name into a field with its text selected,
 * Cancel and Save beside it. Done saves, Back cancels; Save with an invalid name says why in a brief message and keeps the field open.
 */
@Composable
internal fun NameEditRow(current: String, modifier: Modifier = Modifier, sub: String? = null, onCopy: () -> Unit = {}, taken: (String) -> String? = { null }, onError: (String) -> Unit = {}, onSave: (String) -> Unit) {
    val st = rememberSaveable(saver = NameEdit.Saver) { NameEdit() }
    val cs = MaterialTheme.colorScheme
    if (!st.editing) {
        SettingRow(current, sub, modifier, clickLabel = UiText.COPY_DEVICE_ID,
            trailing = { IconButton(onClick = { st.start(current) }) { Icon(PaIcons.Edit, UiText.EDIT_DEVICE_NAME, tint = cs.onSurfaceVariant) } }, onClick = onCopy)
        return
    }
    val focus = remember { FocusRequester() }
    // An invalid name, or the name of another device on the account, says why in a brief message; the field stays open for a valid Save or Cancel.
    fun save() { (st.error ?: taken(st.typed.text))?.let(onError) ?: st.save()?.let(onSave) }
    androidx.activity.compose.BackHandler { st.cancel() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Row(modifier.padding(start = 16.dp, end = 4.dp, top = 8.dp, bottom = 8.dp), verticalAlignment = Alignment.Top) {
        OutlinedTextField(st.typed, { st.typed = it }, Modifier.weight(1f).focusRequester(focus), label = { Text("Device name") }, singleLine = true,
            keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { save() }))
        IconButton(onClick = { st.cancel() }, Modifier.padding(top = 4.dp)) { Icon(PaIcons.Close, "Cancel") }
        IconButton(onClick = { save() }, Modifier.padding(top = 4.dp)) { Icon(PaIcons.Check, "Save name") }
    }
}

/** In-place rename state: Start selects the name, Cancel drops the edit, Save returns the name only when it is valid. */
internal class NameEdit(editing: Boolean = false, typed: TextFieldValue = TextFieldValue()) {
    var editing by mutableStateOf(editing)
    var typed by mutableStateOf(typed)
    /** Empty ("Name too short") or against the name rule ("Invalid characters"): shown in a brief message at Save. */
    val error: String? get() = UiText.nameError(typed.text)
    fun start(current: String) { typed = TextFieldValue(current, TextRange(0, current.length)); editing = true }
    fun cancel() { editing = false }
    /** Only while editing: Enter and a Save tap in one frame submit once. */
    fun save(): String? = typed.text.takeIf { editing && error == null }?.also { editing = false }

    companion object {
        /** Kept through a rotation. */
        val Saver = listSaver<NameEdit, Any>(
            save = { listOf(it.editing, it.typed.text, it.typed.selection.start, it.typed.selection.end) },
            restore = { NameEdit(it[0] as Boolean, TextFieldValue(it[1] as String, TextRange(it[2] as Int, it[3] as Int))) })
    }
}

@Composable
private fun Banners(vm: AppViewModel, prefs: androidx.datastore.preferences.core.Preferences?, onChoosePush: () -> Unit) {
    val context = LocalContext.current
    // Read here, so every check below runs again on each return to the app.
    val tick = resumeTick()
    val n = vm.g.notifier
    val type = prefs?.get(Settings.K.PUSH_TYPE)
    val noPushApp = remember(tick, prefs == null, type) { prefs != null && UnifiedPushSupport.noPushApp(context, type, vm.g.push.hasPlayServices) }
    // Several UnifiedPush apps and none chosen: Choose opens Settings > Push method.
    if (remember(tick, prefs) { prefs != null && UnifiedPushSupport.mustChoose(context, type, vm.g.push.hasPlayServices) }) {
        BannerRow(UiText.CHOOSE_PUSH_APP, "Choose", fault = true, PaIcons.NotificationsOff) { onChoosePush() }
    }
    val me by vm.self.collectAsState()
    val pairingRows by vm.pairings.collectAsState()
    vm.peerEntities.collectAsState().value.let { all -> n.blockedChannelPeer(all)?.let { BannerRow(UiText.blockedChannel(Notifier.deviceName(it, Notifier.listed(all, me?.id, pairingRows.map { r -> r.peerId }.toSet()))), "Fix", fault = true, PaIcons.NotificationsOff) {
        safeStart(context, Intent(SysSettings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(SysSettings.EXTRA_APP_PACKAGE, context.packageName))
    } } }
    val upAt = prefs?.get(Settings.K.UP_REGISTERED_AT)
    if (prefs?.get(Settings.K.PUSH_TYPE) == "unifiedpush" && upAt != null && !Settings.flagOf(prefs, Settings.K.UP_VERIFIED, false) && System.currentTimeMillis() - upAt > 10 * 60_000) {
        // With no UnifiedPush app the cannot-receive card offers Switch back to Google, so this banner does not offer it twice.
        val toGoogle: () -> Unit = { vm.switchPush(toUp = false) }
        val back = if (vm.g.push.hasPlayServices && !noPushApp) SWITCH_TO_GOOGLE to toGoogle else null
        BannerRow("This push server did not deliver. Check your UnifiedPush app.", "Retry", fault = true, PaIcons.Info, coolEnabled(vm, AppViewModel.RETRY_PUSH_KEY), back) { vm.retryPush() }
    }
    // The status call can block up to 2 s, so it runs off the main thread.
    var st by remember { mutableIntStateOf(0) }
    LaunchedEffect(tick) {
        st = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            try { PackageManagerCompat.getUnusedAppRestrictionsStatus(context).get(2, java.util.concurrent.TimeUnit.SECONDS) } catch (e: Exception) { 0 }
        }
    }
    if (st == androidx.core.content.UnusedAppRestrictionsConstants.API_31) {
        BannerRow(UiText.hibernationBanner(), "Settings", fault = false, PaIcons.Info) {
            safeStart(context, IntentCompat.createManageUnusedAppRestrictionsIntent(context, context.packageName))
        }
    }
    val am = context.getSystemService(android.app.ActivityManager::class.java)
    if (am.isBackgroundRestricted) BannerRow("The battery setting \"Restricted\" delays messages.", "Settings", fault = false, PaIcons.Info) {
        safeStart(context, Intent(SysSettings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + context.packageName)))
    }
}

/**
 * "This device cannot receive messages." above [content], on every signed-in tab and on the logged-out screen.
 * [topInset] pads the card below the status bar and takes that inset off [content], for screens that pad it themselves.
 * [enabled] false shows no card but keeps [content] in place, so its state stays when the card may show again.
 */
@Composable
internal fun CannotReceiveHost(vm: AppViewModel, topInset: Boolean, enabled: Boolean = true, content: @Composable () -> Unit) {
    val context = LocalContext.current
    // Read here, so the checks below run again on each return to the app.
    val tick = resumeTick()
    val n = vm.g.notifier
    val prefs = vm.prefs.collectAsState().value
    val google = vm.g.push.hasPlayServices
    val type = prefs?.get(Settings.K.PUSH_TYPE)
    // Live on each resume: a UnifiedPush app installed meanwhile clears the card and gets registered.
    val noPushApp = remember(tick, prefs == null, type) { prefs != null && UnifiedPushSupport.noPushApp(context, type, google) }
    val refused = remember(tick, prefs) { UnifiedPushSupport.refused(context, prefs, google) }
    val setup = remember(tick, prefs) { UnifiedPushSupport.setupError(context, prefs, google) }
    LaunchedEffect(tick) { vm.registerIfInstalled() }
    val off = !n.enabled() || n.mainChannelsBlocked()
    val relay = relayFaultShown(Settings.flagOf(prefs, Settings.K.RELAY_FAULT, false), type, google)
    // The push address could not be sent: line 2 says why.
    val pushError = prefs?.get(Settings.K.PUSH_ERROR)
    val cannot = UiText.cannotReceive(n.enabled(), n.mainChannelsBlocked(), noPushApp, refused != null || setup != null || pushError != null, relay)
    val shown = enabled && cannot
    var getApp by rememberSaveable { mutableStateOf(false) }
    val top = WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
    Column(Modifier.fillMaxSize()) {
        if (shown) {
            // Check again reads each cause on this device live, at the tap.
            val check = UiText.CHECK_AGAIN to check@{
                // Play services that need an update or are disabled: Google's dialog first.
                if ((context as? android.app.Activity)?.let { vm.g.push.resolvePlayServices(it) } == true) return@check
                val p = vm.prefs.value
                vm.checkAgain(!n.enabled() || n.mainChannelsBlocked() || (p != null && UnifiedPushSupport.noPushApp(context, p[Settings.K.PUSH_TYPE], google)) ||
                    UnifiedPushSupport.refused(context, p, google) != null || UnifiedPushSupport.setupError(context, p, google) != null)
            }
            // Check again on the left; the card's own fix, the primary action, on the right.
            val (reason, actions) = when {
                off -> UiText.CANNOT_RECEIVE_NOTIFICATIONS_OFF to listOf<Pair<String, () -> Unit>>(check, "Fix" to {
                    safeStart(context, Intent(SysSettings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(SysSettings.EXTRA_APP_PACKAGE, context.packageName))
                })
                noPushApp -> {
                    val toGoogle: () -> Unit = { vm.switchPush(toUp = false) }
                    UiText.noPushApp(google) to (listOf(check) + (if (google) listOf(SWITCH_TO_GOOGLE to toGoogle) else emptyList()) +
                        listOf<Pair<String, () -> Unit>>(UiText.GET_PUSH_APP to { getApp = true }))
                }
                refused != null -> UiText.pushRefused(refused.first, refused.second, google) to listOf(check)
                setup != null -> setup to listOf(check)
                pushError != null -> pushError to listOf(check)
                else -> UiText.RELAY_FAULT to listOf(check)
            }
            val checkOn = coolEnabled(vm, AppViewModel.CHECK_AGAIN_KEY)
            CannotReceiveBanner(reason, actions, greyed = UiText.CHECK_AGAIN.takeUnless { checkOn },
                Modifier.then(if (topInset) Modifier.windowInsetsPadding(top) else Modifier).padding(horizontal = 16.dp, vertical = 8.dp))
        }
        if (getApp) GetPushAppDialog(vm) { getApp = false }
        Box(Modifier.weight(1f).then(if (shown && topInset) Modifier.consumeWindowInsets(WindowInsets.safeDrawing.only(WindowInsetsSides.Top)) else Modifier)) { content() }
    }
}

/**
 * Store listings of the UnifiedPush apps: Google Play for the play build on a device with Play services, else F-Droid
 * (a device without them cannot install from Play). Sunup is on F-Droid only.
 */
internal fun ntfyUrl(playBuild: Boolean, google: Boolean): String =
    if (playBuild && google) "https://play.google.com/store/apps/details?id=io.heckel.ntfy" else "https://f-droid.org/packages/io.heckel.ntfy/"
private const val SUNUP_URL = "https://f-droid.org/packages/org.unifiedpush.distributor.sunup/"

/** Get a UnifiedPush app: ntfy (recommended) or Sunup, each with one line on what it is; a tap opens its store listing. */
@Composable
internal fun GetPushAppDialog(vm: AppViewModel, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val google = vm.g.push.hasPlayServices
    fun get(url: String) { onDismiss(); startOrToast(context, Intent(Intent.ACTION_VIEW, Uri.parse(url))) { vm.message.value = it } }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(UiText.GET_PUSH_APP) },
        text = {
            Column {
                for ((name, about, url) in listOf(Triple(UiText.NTFY_NAME, UiText.NTFY_ABOUT, ntfyUrl(BuildConfig.FLAVOR == "play", google)),
                    Triple(UiText.SUNUP_NAME, UiText.SUNUP_ABOUT, SUNUP_URL))) {
                    ListItem(modifier = Modifier.clickable(role = Role.Button) { get(url) }, colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                        headlineContent = { Text(name) }, supportingContent = { Text(about) })
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Cancel") } })
}

/** The relay-side card: the stored mark, for Google push only (UnifiedPush faults are never on the relay server's side). */
internal fun relayFaultShown(fault: Boolean, type: String?, google: Boolean): Boolean = fault && !UnifiedPushSupport.active(type, google)

/** The action that sets the push method back to Google, on the banner that matches the UnifiedPush fault. */
internal const val SWITCH_TO_GOOGLE = "Switch back to Google"

/** Push method option for Google push. A package name always holds a dot, so it never matches. */
internal const val PUSH_GOOGLE = "google"

/** Push method options: Google where Play services run (never on the build without Google), then each installed UnifiedPush app by name. */
internal fun pushOptions(google: Boolean, apps: List<Pair<String, String>>): List<String> =
    (if (google) listOf(PUSH_GOOGLE) else emptyList()) + UiText.sortedByName(apps, { it.second }).map { it.first }

/** A pick runs unless it is the option in use; Google with no token yet (an earlier fetch failed) runs again. */
internal fun pushPickRuns(choice: String, current: String?, token: String?): Boolean = choice != current || (choice == PUSH_GOOGLE && token == null)

/** Push method value: Google, the UnifiedPush app's name, or None available when no push service can be used. */
internal fun pushMethodName(o: String?, apps: List<Pair<String, String>>): String =
    if (o == PUSH_GOOGLE) "Google" else apps.firstOrNull { it.first == o }?.second ?: UiText.PUSH_NONE_AVAILABLE

/** The option in use: Google unless UnifiedPush is the push method, then the saved UnifiedPush app (null when none). */
internal fun pushCurrent(type: String?, google: Boolean, saved: String?): String? =
    if (UnifiedPushSupport.active(type, google)) saved else PUSH_GOOGLE

/** "This device cannot receive messages." with its reason on line 2 and its actions; it has no close control. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CannotReceiveBanner(reason: String, actions: List<Pair<String, () -> Unit>>, greyed: String?, modifier: Modifier) {
    val cs = MaterialTheme.colorScheme
    Card(modifier.fillMaxWidth(), shape = RoundedCornerShape(20.dp),
        colors = CardDefaults.cardColors(containerColor = cs.errorContainer, contentColor = cs.onErrorContainer)) {
        Column(Modifier.padding(start = 16.dp, top = 16.dp, end = 8.dp, bottom = 8.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Icon(PaIcons.NotificationsOff, null)
                Column(Modifier.weight(1f)) {
                    Text(UiText.CANNOT_RECEIVE, style = MaterialTheme.typography.titleSmall)
                    Text(reason, style = MaterialTheme.typography.bodyMedium)
                }
            }
            if (actions.isNotEmpty()) FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                for ((label, onClick) in actions) TextButton(onClick = onClick, enabled = label != greyed, colors = ButtonDefaults.textButtonColors(contentColor = cs.onErrorContainer)) { Text(label) }
            }
        }
    }
}

/** false for 10 s after a tap of the [key] control ([AppViewModel.coolTaps]), then true again by itself. */
@Composable
private fun coolEnabled(vm: AppViewModel, key: String): Boolean {
    val tapped = vm.coolTaps.collectAsState().value[key]
    var ungrey by remember { mutableStateOf(0L) }
    LaunchedEffect(tapped) {
        val left = (tapped ?: return@LaunchedEffect) + AppViewModel.TRY_AGAIN_GREY_MS - System.currentTimeMillis()
        if (left > 0) delay(left)
        ungrey = System.currentTimeMillis()
    }
    return AppViewModel.tryAgainEnabled(tapped, maxOf(System.currentTimeMillis(), ungrey))
}

/** Fault banners on errorContainer, advice on surfaceContainerHigh. */
@Composable
private fun BannerRow(text: String, action: String, fault: Boolean, icon: ImageVector, enabled: Boolean = true, second: Pair<String, () -> Unit>? = null, onClick: () -> Unit) {
    val cs = MaterialTheme.colorScheme
    Card(Modifier.fillMaxWidth(), shape = RoundedCornerShape(20.dp),
        colors = CardDefaults.cardColors(containerColor = if (fault) cs.errorContainer else cs.surfaceContainerHigh,
            contentColor = if (fault) cs.onErrorContainer else cs.onSurface)) {
        Column(Modifier.padding(start = 16.dp, top = 16.dp, end = 8.dp, bottom = 8.dp)) {
            Row(Modifier.padding(end = 8.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                Icon(icon, null)
                Text(text, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                // The second action on the left; the banner's own action, the primary one, on the right.
                second?.let { (label, go) -> TextButton(onClick = go, colors = ButtonDefaults.textButtonColors(
                    contentColor = if (fault) cs.onErrorContainer else cs.primary)) { Text(label) } }
                TextButton(onClick = onClick, enabled = enabled, colors = ButtonDefaults.textButtonColors(
                    contentColor = if (fault) cs.onErrorContainer else cs.primary)) { Text(action) }
            }
        }
    }
}

/** One peer in the Peers group: icon tile, name, platform, status line, overflow menu; the menu holds the per-device options. */
@Composable
private fun PeerRow(vm: AppViewModel, p: Peer, now: Long, highlighted: Boolean, selfId: String?, modifier: Modifier, rejected: Boolean = false,
                    onSend: (() -> Unit)? = null, onDelete: () -> Unit, onRemove: () -> Unit) {
    val x = label(p)
    var menu by remember { mutableStateOf(false) }
    val pairingAgain by vm.pairingAgain.collectAsState()
    val running by vm.running.collectAsState()
    val ents by vm.peerEntities.collectAsState()
    val prefs by vm.prefs.collectAsState()
    val shareShown = prefs?.get(Settings.K.SHARE_OFF)?.contains(p.id) != true
    val grey = p.missing || !p.reachable
    val cs = MaterialTheme.colorScheme
    // Pairing and note lines replace the status line (catalog order).
    val stateText = when {
        !p.pinned -> null
        p.offersPairAgain -> UiText.WANTS_TO_PAIR_AGAIN
        p.rejectsMe -> UiText.REJECTED_THIS_DEVICE
        p.notPairedOnPeer -> if (p.listDeniesMe) UiText.rejectedBy(x) else UiText.notPairedOn(x)
        p.waiting -> UiText.waitingCodesMatch(x)
        p.missing -> null
        p.declined -> UiText.rejectedBy(x)
        else -> null
    }
    val note = if (p.note == PairingEngine.NAME_UNREADABLE) UiText.nameUnreadable(p.platform) else p.note
    val lines = listOfNotNull(note, stateText)
    Column(modifier.then(if (highlighted) Modifier.background(cs.secondaryContainer) else Modifier)) {
        ListItem(
            // A paired device that can receive opens Send with only it picked; a greyed one explains why.
            modifier = Modifier.clickable(enabled = grey || (onSend != null && p.inAll), role = Role.Button) {
                if (grey) vm.tapGreyed() else { vm.sendOneOff.value = p.id; onSend?.invoke() }
            },
            colors = ListItemDefaults.colors(containerColor = Color.Transparent),
            leadingContent = { IconTile(platformIcon(p.platform), dim = grey) },
            headlineContent = {
                Text(x, Modifier.alpha(if (grey) 0.6f else 1f), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium)
            },
            supportingContent = {
                // Status icons sit at the right end of the status line, so the name and other lines keep their full width.
                LinesBesideIcons({
                    // A device with no known name already names its platform ("New Android device").
                    if (p.name != null) Text(AppEffects.platformLabel(p.platform))
                    Text("ID: ${UiText.shortDeviceId(p.id)}")
                    UiText.addedLine(p.created)?.let { AddedLine(it) }
                }, {
                    if (lines.isEmpty()) { val (k, w) = UiText.status(p); StatusLine(k, w) } else Column { for (l in lines) Text(l) }
                }) {
                    val se = ents.firstOrNull { it.id == p.id }
                    if (p.pinned && se != null) {
                        PeerStatusIcons(listOf(
                            // In the order of the menu items.
                            PaIcons.Send to PeerStatus("Send screen", !p.hidden),
                            PaIcons.Share to PeerStatus("Sharing shortcut", shareShown),
                            PaIcons.Notifications to PeerStatus("Content in notifications", se.showContent && Policy.peerSwitchEnabled(Settings.flagOf(prefs, Settings.K.SHOW_CONTENT, true))),
                            PaIcons.Lock to PeerStatus("Content on lock screen", se.lockScreen && Policy.peerLockEnabled(Settings.flagOf(prefs, Settings.K.SHOW_CONTENT, true), Settings.flagOf(prefs, Settings.K.LOCK_SCREEN, true), se.showContent)),
                            PaIcons.Watch to PeerStatus("Watch", se.watch && Policy.peerSwitchEnabled(Settings.flagOf(prefs, Settings.K.WATCH, true))),
                        ))
                    }
                }
            },
            trailingContent = {
                Box {
                    IconButton(onClick = { menu = true }) { Icon(PaIcons.MoreVert, UiText.moreOptionsFor(x)) }
                    // Cap the height to the visible window less the menu's own 48dp margins, so a tall menu (large font, short window)
                    // scrolls inside the screen instead of running under the status or navigation bar.
                    val view = LocalView.current
                    val visible = android.graphics.Rect().also { view.getWindowVisibleDisplayFrame(it) }.height()
                    val maxH = with(LocalDensity.current) { visible.toDp() } - 96.dp
                    DropdownMenu(menu, { menu = false }, Modifier.heightIn(max = maxH.coerceAtLeast(96.dp))) {
                        val e = ents.firstOrNull { it.id == p.id }
                        val gs = vm.g.settings
                        val showOn = Policy.peerSwitchEnabled(gs.showContent)
                        val lockOn = Policy.peerLockEnabled(gs.showContent, gs.lockScreen, e?.showContent ?: true)
                        // The tick is the state, so each row reads as a checkbox; "Show device on Send screen" is stored as the inverse (hidden).
                        if (p.pinned) CheckItem("Show device on Send screen", !p.hidden) { menu = false; vm.setHidden(p.id, !p.hidden) }
                        // Per device, on by default.
                        if (p.pinned) CheckItem("Show shortcut in sharing menu", shareShown) { menu = false; vm.setShareShown(p.id, !shareShown) }
                        if (p.pinned && e != null) {
                            // The two "Show" items, then a line; with no content items next, the line above Remove sets them apart.
                            HorizontalDivider()
                            CheckItem("Show message content in notifications", e.showContent && showOn, showOn) { vm.setPeerSwitch(p.id, showContent = !e.showContent) }
                            CheckItem("Show message content on lock screen", e.lockScreen && lockOn, lockOn) { vm.setPeerSwitch(p.id, lock = !e.lockScreen) }
                            CheckItem("Send messages to watch", e.watch && Policy.peerSwitchEnabled(gs.watch), Policy.peerSwitchEnabled(gs.watch)) { vm.setPeerSwitch(p.id, watch = !e.watch) }
                        }
                        HorizontalDivider()
                        // One line above the removal items: Delete (a missing device only) and Remove sit together under it.
                        if (p.missing) DropdownMenuItem(text = { Text("Delete") }, onClick = { menu = false; onDelete() })
                        DropdownMenuItem(text = { Text("Remove device from account") }, onClick = { menu = false; onRemove() })
                    }
                }
            },
        )
        val inset = Modifier.padding(start = 72.dp, end = 16.dp)
        if (selfId != null && p.platform == "cli" && !p.pinned && !p.hidden) {
            Text(UiText.pairCommandLine(x, selfId), inset.padding(bottom = 8.dp), style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
        }
        when {
            // Reject and Pair share the row width, in the larger label size iOS uses.
            !p.pinned || rejected -> Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                // A rejected device (Rejected devices section) offers only Pair.
                if (!rejected) OutlinedButton(onClick = { vm.deny(p.id) }, Modifier.weight(1f).heightIn(min = 48.dp), enabled = "deny:${p.id}" !in running, colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.error)) { Text("Reject", style = WIDE_BUTTON_TEXT) }
                // A rejected device that was pinned drops its old pin first, then starts a new pairing.
                if (p.pinned) TonalGreenButton(onClick = { vm.pairAgain(p.id) }, text = "Pair", modifier = Modifier.weight(1f), enabled = p.id !in pairingAgain, style = WIDE_BUTTON_TEXT)
                else TonalGreenButton(onClick = { vm.pair(p.id) }, text = "Pair", modifier = Modifier.weight(1f), enabled = "pair:${p.id}" !in running, style = WIDE_BUTTON_TEXT)
            }
            // Asked to pair again, or rejected this device: Reject cancels the old pairing and rejects; Pair cancels it and starts a new one.
            p.offersPairAgain || p.rejectsMe -> Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedButton(onClick = { vm.rejectAgain(p.id) }, Modifier.weight(1f).heightIn(min = 48.dp), enabled = "deny:${p.id}" !in running && p.id !in pairingAgain,
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.error)) { Text("Reject", style = WIDE_BUTTON_TEXT) }
                TonalGreenButton(onClick = { vm.pairAgain(p.id) }, text = "Pair", modifier = Modifier.weight(1f), enabled = p.id !in pairingAgain && "deny:${p.id}" !in running, style = WIDE_BUTTON_TEXT)
            }
            p.notPairedOnPeer -> Row(inset.padding(bottom = 8.dp)) {
                OutlinedButton(onClick = { vm.cancelPairing(p.id) }, Modifier.heightIn(min = 48.dp), enabled = "cancel:${p.id}" !in running) { Text("Cancel pairing request") }
            }
            p.waiting -> ButtonRow(inset.padding(bottom = 8.dp)) {
                OutlinedButton(onClick = { vm.cancelPairing(p.id) }, Modifier.heightIn(min = 48.dp), enabled = "cancel:${p.id}" !in running) { Text("Cancel pairing request") }
                WaitingSendAgain(vm, p, now)
            }
        }
    }
}

/** The "Added: 2026-11-23" line of a device: smaller and dimmer than its "ID:" line. */
@Composable
internal fun AddedLine(text: String) {
    Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

/** Small non-interactive icons for the per-device settings; greyed when off; one combined label for the group. */
@Composable
internal fun PeerStatusIcons(items: List<Pair<ImageVector, PeerStatus>>) {
    val label = peerStatusLabel(items.map { it.second })
    Row(Modifier.clearAndSetSemantics { contentDescription = label }, horizontalArrangement = Arrangement.spacedBy(3.dp), verticalAlignment = Alignment.CenterVertically) {
        for ((icon, st) in items) Icon(icon, null, Modifier.size(16.dp).alpha(if (st.on) 1f else 0.38f))
    }
}

/**
 * A device row's lines, then its [status] line with the status icons at its right end. The icons go on a line of
 * their own under it only when they do not fit beside it (a long status, a small screen, or a large font).
 */
@Composable
internal fun LinesBesideIcons(lines: @Composable () -> Unit, status: @Composable () -> Unit, icons: @Composable () -> Unit) {
    Column {
        lines()
        Layout({ Box { status() }; Box { icons() } }) { (t, i), c ->
            val ip = i.measure(c.copy(minWidth = 0, minHeight = 0))
            val gap = if (ip.width > 0) 8.dp.roundToPx() else 0
            val w = c.maxWidth - ip.width - gap
            if (t.maxIntrinsicWidth(c.maxHeight) <= w) {
                // One line: the status at the start, the icons at the end; both centred vertically.
                val tp = t.measure(Constraints(maxWidth = w, maxHeight = c.maxHeight))
                val h = maxOf(tp.height, ip.height, c.minHeight)
                layout(c.maxWidth, h) { tp.placeRelative(0, ((h - tp.height) / 2f).roundToInt()); ip.placeRelative(c.maxWidth - ip.width, ((h - ip.height) / 2f).roundToInt()) }
            } else {
                val tp = t.measure(c.copy(minWidth = 0, minHeight = 0))
                val top = tp.height + 4.dp.roundToPx()
                layout(c.maxWidth, maxOf(top + ip.height, c.minHeight)) { tp.placeRelative(0, 0); ip.placeRelative(0, top) }
            }
        }
    }
}

/**
 * Buttons in a row, in the order given, at the start (or at the [end]). When they do not all fit whole, they stack
 * instead, the last (primary) button on top, so no label breaks inside a word.
 */
@Composable
internal fun ButtonRow(modifier: Modifier = Modifier, end: Boolean = false, content: @Composable () -> Unit) {
    Layout(content, modifier) { ms, c ->
        val gap = 8.dp.roundToPx()
        val fits = ms.sumOf { it.maxIntrinsicWidth(c.maxHeight) } + gap * (ms.size - 1).coerceAtLeast(0) <= c.maxWidth
        if (fits) {
            // As a Row with spacedBy(8.dp): each button measured in the space left, top aligned.
            var left = c.maxWidth
            val ps = ms.map { m -> m.measure(Constraints(maxWidth = left.coerceAtLeast(0), maxHeight = c.maxHeight)).also { left -= it.width + gap } }
            val sum = ps.sumOf { it.width } + gap * (ps.size - 1).coerceAtLeast(0)
            val w = maxOf(sum, c.minWidth)
            layout(w, maxOf(ps.maxOfOrNull { it.height } ?: 0, c.minHeight)) {
                var x = if (end) w - sum else 0
                for (p in ps) { p.placeRelative(x, 0); x += p.width + gap }
            }
        } else {
            val ps = ms.reversed().map { it.measure(c.copy(minWidth = 0, minHeight = 0)) }
            val w = maxOf(ps.maxOf { it.width }, c.minWidth)
            layout(w, maxOf(ps.sumOf { it.height } + gap * (ps.size - 1), c.minHeight)) {
                var y = 0
                for (p in ps) { p.placeRelative(if (end) w - p.width else 0, y); y += p.height + gap }
            }
        }
    }
}

/** Label size of the full-width Reject and Pair buttons on device rows: 17 sp Medium, as on iOS. */
internal val WIDE_BUTTON_TEXT = androidx.compose.ui.text.TextStyle(fontSize = 17.sp, fontWeight = FontWeight.Medium)

/** "Send again" while waiting for the peer's approve, after a failed send. */
@Composable
private fun WaitingSendAgain(vm: AppViewModel, p: Peer, now: Long) {
    val r = p.lastApproveResult
    val running by vm.running.collectAsState()
    if (r != null && r != "sent" && r != "stored" && r != "denied") {
        TextButton(onClick = { vm.approve(p.id) }, enabled = now - p.lastSendAt >= 60_000 && "approve:${p.id}" !in running) { Text("Send again") }
    }
}

/** Pairing card: header, fingerprint plate with Deny / Approve, or the other pairing states; footer with Cancel pairing request and the timeout. */
@Composable
private fun PairingCard(vm: AppViewModel, p: Peer, row: PairingRow, now: Long, modifier: Modifier) {
    val x = label(p)
    val ex = LocalPaExtra.current
    val cs = MaterialTheme.colorScheme
    val shape = RoundedCornerShape(24.dp)
    val shown = row.state == PairState.SHOWN && !p.waiting
    val prompted = row.role == PairRole.X && row.state == PairState.PROMPTED
    val body = MaterialTheme.typography.bodyMedium
    val running by vm.running.collectAsState()
    // A card open across the no-reply mark turns to the error on its own (a local re-render, no network call).
    var late by remember { mutableStateOf(0L) }
    LaunchedEffect(row.state, row.waitFrom, row.startedAt) {
        val left = (row.waitFrom ?: row.startedAt) + PairingEngine.NO_REPLY_MS - System.currentTimeMillis()
        if (left > 0) { delay(left); late = System.currentTimeMillis() }
    }
    val stillHolds = PairingEngine.hint(row, p, now) == PairDecide.Hint.STILL_HOLDS
    val noReply = !stillHolds && PairingEngine.noReply(row, maxOf(now, late))
    // Try again greys for 10 s after a tap and turns on again by itself.
    val tapped = vm.tryAgainTaps.collectAsState().value[p.id]
    var ungrey by remember { mutableStateOf(0L) }
    LaunchedEffect(tapped) {
        val left = (tapped ?: return@LaunchedEffect) + AppViewModel.TRY_AGAIN_GREY_MS - System.currentTimeMillis()
        if (left > 0) delay(left)
        ungrey = System.currentTimeMillis()
    }
    Column(modifier.padding(horizontal = 16.dp).fillMaxWidth().clip(shape).background(ex.tile).border(1.dp, ex.pairBorder, shape)
        // Bottom padding as wide as the gap above the footer, so Cancel pairing request does not sit on the border.
        .padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 12.dp)) {
        Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            IconTile(platformIcon(p.platform))
            Column {
                val awaiting = row.state == PairState.SHOWN && p.waiting
                val title = when {
                    awaiting -> UiText.awaitingResponse(p.platform)
                    shown || prompted -> UiText.pairWithNew(p.platform)
                    else -> x
                }
                Text(title, style = MaterialTheme.typography.titleMedium)
                // The title names the platform unless it shows a known name.
                if (title == p.name) Text(AppEffects.platformLabel(p.platform), style = body, color = cs.onSurfaceVariant)
                Text("ID: ${UiText.shortDeviceId(p.id)}", style = body, color = cs.onSurfaceVariant)
                if (!awaiting) UiText.addedLine(p.created)?.let { AddedLine(it) }
            }
        }
        Spacer(Modifier.height(16.dp))
        when {
            // Codes match tapped here: the code stays up while the other device confirms.
            row.state == PairState.SHOWN && p.waiting -> {
                FingerprintPlate(row.fingerprint.orEmpty())
                WaitingSendAgain(vm, p, now)
            }
            row.state == PairState.SHOWN -> {
                FingerprintPlate(row.fingerprint.orEmpty())
                Spacer(Modifier.height(16.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    OutlinedButton(onClick = { vm.deny(p.id) }, Modifier.weight(1f).heightIn(min = 48.dp), enabled = "deny:${p.id}" !in running,
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = cs.error),
                        border = androidx.compose.foundation.BorderStroke(1.dp, cs.error)) { Text("Codes differ") }
                    TonalGreenButton(onClick = { vm.approve(p.id) }, text = "Codes match", modifier = Modifier.weight(1f),
                        enabled = "approve:${p.id}" !in running)
                }
            }
            prompted -> {
                Text("A new device wants to pair.", style = body, color = cs.onSurfaceVariant)
                Spacer(Modifier.height(12.dp))
                GreenButton(onClick = { vm.reply(p.id) }, text = "Reply", icon = null, modifier = Modifier.fillMaxWidth(), enabled = "reply:${p.id}" !in running)
            }
            noReply -> {
                Text(UiText.noReplyFrom(x), style = body, color = cs.error)
                TextButton(onClick = { vm.tryAgainPair(p.id) }, enabled = AppViewModel.tryAgainEnabled(tapped, maxOf(now, late, ungrey))) { Text("Try again") }
            }
            row.role == PairRole.X -> Text(UiText.repliedWaiting(x), style = body, color = cs.onSurfaceVariant)
            else -> {
                Text(UiText.waitingReply(x), style = body, color = cs.onSurfaceVariant)
                if (stillHolds) Text(UiText.stillHolds(x), style = body, color = cs.onSurfaceVariant)
            }
        }
        if (!noReply && row.role == PairRole.N && row.state != PairState.PROMPTED && !(row.state == PairState.SHOWN && p.approveVerified)) {
            TextButton(onClick = { vm.sendAgainPair(p.id) }, enabled = now - row.lastSendAt >= PairingEngine.SEND_AGAIN_MS) { Text("Send again") }
        }
        Spacer(Modifier.height(12.dp))
        // Divider across the full card width (out through the 16 dp side padding).
        HorizontalDivider(Modifier.layout { m, c ->
            val extra = 32.dp.roundToPx()
            val pl = m.measure(c.copy(minWidth = c.maxWidth + extra, maxWidth = c.maxWidth + extra))
            layout(c.maxWidth, pl.height) { pl.place(-extra / 2, 0) }
        }, color = cs.outlineVariant)
        PairingFooter("Times out in " + Countdown.format(row.startedAt, now), enabled = "cancel:${p.id}" !in running) { vm.cancelPairing(p.id) }
    }
}

/** Arrangement.SpaceBetween that keeps at least [gap] between items, so a FlowRow wraps an item instead of placing it flush. */
private class SpaceBetweenMin(gap: Dp) : Arrangement.Horizontal {
    override val spacing = gap
    override fun Density.arrange(totalSize: Int, sizes: IntArray, layoutDirection: LayoutDirection, outPositions: IntArray) =
        with(Arrangement.SpaceBetween) { arrange(totalSize, sizes, layoutDirection, outPositions) }
}

/** Pairing card footer: Cancel pairing request at the left, the timeout at the right, or under the button when both do not fit. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PairingFooter(timeout: String, enabled: Boolean = true, onCancel: () -> Unit) {
    val cs = MaterialTheme.colorScheme
    FlowRow(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = SpaceBetweenMin(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedButton(onClick = onCancel, Modifier.heightIn(min = 48.dp), enabled = enabled) { Text("Cancel pairing request") }
        Row(Modifier.align(Alignment.CenterVertically), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(PaIcons.Schedule, null, Modifier.size(16.dp), tint = cs.onSurfaceVariant)
            Text(timeout, style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
        }
    }
}

/** Plate with the caps label and four mono cells; read as one element, character by character. */
@Composable
internal fun FingerprintPlate(code: String) {
    val ex = LocalPaExtra.current
    val cs = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(ex.plate).padding(horizontal = 12.dp, vertical = 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.clearAndSetSemantics {}, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(painterResource(R.drawable.ic_notify), null, Modifier.size(13.dp), tint = cs.primary)
            Text("Pairing code", style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold), color = cs.onSurfaceVariant)
        }
        Spacer(Modifier.height(12.dp))
        val shape = RoundedCornerShape(14.dp)
        val sem = Modifier.clearAndSetSemantics { contentDescription = UiText.fingerprintLabel(code) }
        // The cells always share one row: each cell narrows to fit the width, and the glyph follows the cell,
        // so a large font size makes it no bigger than the cell holds.
        BoxWithConstraints(sem.fillMaxWidth(), contentAlignment = Alignment.Center) {
            val gap = 10.dp
            val w = ((maxWidth - gap * (code.length - 1).coerceAtLeast(0)) / code.length.coerceAtLeast(1)).coerceIn(0.dp, 64.dp)
            val glyph = minOf(with(LocalDensity.current) { FingerprintText.fontSize.toDp() }, w * 0.625f)
            val style = with(LocalDensity.current) { FingerprintText.copy(fontSize = glyph.toSp(), lineHeight = (glyph * 1.2f).toSp()) }
            Row(horizontalArrangement = Arrangement.spacedBy(gap)) {
                for (c in code) Box(Modifier.width(w).heightIn(min = w * 76f / 64f).clip(shape).background(ex.fpCell).border(1.dp, cs.outline, shape), Alignment.Center) {
                    Text(c.toString(), style = style, color = cs.onSurface, maxLines = 1) // one ink for every cell
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        Text(UiText.CONFIRM_CODE, style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant, textAlign = TextAlign.Center)
    }
}

/** A checkable menu row: the tick is the state; greyed while disabled. */
@Composable
private fun CheckItem(text: String, checked: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    DropdownMenuItem(text = { Text(text) }, onClick = onClick, enabled = enabled,
        modifier = Modifier.semantics { role = Role.Checkbox; toggleableState = ToggleableState(checked) },
        trailingIcon = { Checkbox(checked, null, enabled = enabled) })
}

/** A switch row; the whole row is the toggle target. */
@Composable
fun SwitchRow(text: String, checked: Boolean, enabled: Boolean = true, sub: String? = null, modifier: Modifier = Modifier, onChange: (Boolean) -> Unit) {
    val cs = MaterialTheme.colorScheme
    Row(modifier.fillMaxWidth().heightIn(min = 56.dp).toggleable(checked, enabled = enabled, role = Role.Switch, onValueChange = onChange)
        .padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).padding(end = 16.dp)) {
            Text(text, style = MaterialTheme.typography.bodyLarge, color = if (enabled) cs.onSurface else cs.onSurface.copy(alpha = 0.38f))
            sub?.let { Text(it, color = cs.onSurfaceVariant, style = MaterialTheme.typography.bodySmall) }
        }
        Switch(checked, null, enabled = enabled)
    }
}

private val Modifier.rowPad get() = this.padding(horizontal = 16.dp)

/** Send: field, counter and "Send as URL" (a phone number: its caption and "Send as text" above it), then the device chips just above the green Send pinned at the bottom (above the keyboard). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SendScreen(vm: AppViewModel, initial: String = "", preselect: String? = null, title: String? = null, inDialog: Boolean = false, onPair: () -> Unit = {},
               initialFile: Uri? = null, onSent: (AppViewModel.SendResult) -> Unit = {}) {
    val shots = BuildConfig.SCREENSHOT_MODE && ScreenshotMode.on && title != null
    var text by rememberSaveable { mutableStateOf(if (shots) ScreenshotMode.sendText else initial) }
    var asText by rememberSaveable { mutableStateOf(false) }
    // Count with the text, so a repeat of the same result still shows a snackbar.
    var result by remember { mutableStateOf<Pair<Int, String>?>(null) }
    val peers by vm.peers.collectAsState()
    val me by vm.self.collectAsState()
    val pairingRows by vm.pairings.collectAsState()
    // A chip name gets its ID only when another device the Devices list shows has the same name.
    val listed = listedPeers(peers, me?.id, pairingRows.map { it.peerId }.toSet())
    val all = vm.allPeers()
    // Saved, so the chosen devices stay chosen through a rotation.
    val picked = rememberSaveable(saver = listSaver({ it.toList() }, { it.toMutableStateList() })) {
        mutableStateListOf<String>().apply { preselect?.let { add(it) }; if (shots) addAll(ScreenshotMode.sendTo) }
    }
    // Last selection (local only): applied once the device list has loaded, unless a preselect or the screenshot data already chose.
    // With exactly one device that can receive, it is preselected.
    val canReceive = others(peers, me?.id).filter { it.inAll }.map { it.id }
    var restored by rememberSaveable { mutableStateOf(shots || picked.isNotEmpty()) }
    // Only devices that can receive now are sent to and counted: a chosen device that turns logged out,
    // unapproved or leaves All drops out, and so does a preselect that cannot receive.
    val sendTo = UiText.sendable(picked, canReceive)
    // A device tapped in Devices: only it is picked, this once; the saved choice stays until a send.
    val oneOff by vm.sendOneOff.collectAsState()
    var tookOneOff by remember { mutableStateOf(false) }
    // A send of a one-off pick saves the choice only once it reached a device; [oneOffSave] is the choice it sent.
    var oneOffPick by rememberSaveable { mutableStateOf(false) }
    var oneOffSave by rememberSaveable { mutableStateOf<List<String>?>(null) }
    LaunchedEffect(oneOff) {
        val id = oneOff ?: return@LaunchedEffect
        vm.sendOneOff.value = null
        tookOneOff = true
        oneOffPick = true
        restored = true
        picked.clear()
        picked.add(id)
    }
    LaunchedEffect(canReceive) {
        if (!restored && canReceive.isNotEmpty()) {
            restored = true
            // Suspends, never blocks the main thread. A chip tapped meanwhile is not added twice.
            val last = vm.g.settings.lastSendTo()
            if (tookOneOff) return@LaunchedEffect
            picked.addAll(UiText.rememberedSelection(last, canReceive).filter { it !in picked })
            if (picked.isEmpty() && canReceive.size == 1) picked.add(canReceive[0])
        }
    }
    val scope = rememberCoroutineScope()
    // One type per message: a chosen file takes the place of the message box until it is removed.
    val chosen by vm.files.chosen.collectAsState()
    val pickFile = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) vm.files.choose(uri) }
    var fileTaken by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(initialFile) { if (initialFile != null && !fileTaken) { fileTaken = true; vm.files.choose(initialFile) } }
    val bytes = SendAsUrl.bytes(text, asText)
    val prefs by vm.prefs.collectAsState()
    // Hidden until the settings load, so the chip does not flash on for a user who turned it off.
    val showAll = prefs?.get(Settings.K.SHOW_ALL) ?: (prefs != null)
    val ex = LocalPaExtra.current
    val cs = MaterialTheme.colorScheme
    // The app's one snackbar; the share sheet has none, so it keeps its own.
    val shared = LocalSnackbar.current
    val snack = shared ?: remember { SnackbarHostState() }
    LaunchedEffect(result) { result?.let { snack.showSnackbar(UiText.brief(it.second)) } }
    // A result about the last send goes away once the message or the chosen devices change.
    DismissSnackbarOnChange(snack, text to picked.toList())
    val keyboardUp = WindowInsets.isImeVisible
    // With the keyboard up the field keeps at least 2 lines: the counter and "Send as URL" row gives way,
    // the device chips and Send do not.
    var areaPx by remember { mutableIntStateOf(0) }
    var chipsPx by remember { mutableIntStateOf(0) }
    var extrasPx by remember { mutableIntStateOf(0) }
    // 2 text lines + 16 dp padding above and below them + 8 dp for the label on the border (+ 16 dp top padding without a title).
    val density = LocalDensity.current
    val lineHeight = MaterialTheme.typography.bodyLarge.lineHeight
    val linesPx = { n: Int -> with(density) { (lineHeight * n).roundToPx() + (if (title == null) 56.dp else 40.dp).roundToPx() } }
    val twoLinesPx = linesPx(2)
    val extras = UiText.sendExtrasShown(keyboardUp, areaPx, chipsPx, extrasPx, twoLinesPx)
    // Landscape or a large font: when the field cannot keep 4 lines (2 with the keyboard up) above the chips,
    // the page scrolls instead, so the field stays usable and every chip can be reached.
    val scrolls = sendScrolls(areaPx, chipsPx, if (extras) extrasPx else 0, if (keyboardUp) twoLinesPx else linesPx(4))
    // In the share sheet dialog it is as tall as its content, up to the dialog's limit.
    val fill = if (inDialog) Modifier.fillMaxWidth() else Modifier.fillMaxSize()
    Box(fill.imePadding()) {
        Column(fill) {
            title?.let { PaTopBar(it) }
            // Chips and Send keep their space, and the field gets what is left; when that is too little, the page scrolls.
            Column(Modifier.weight(1f, fill = !inDialog).fillMaxWidth().onSizeChanged { areaPx = it.height }
                .then(if (scrolls) Modifier.verticalScroll(rememberScrollState()) else Modifier)) {
                // The field and its caption row take the free space, so the chips sit at the bottom, just above Send.
                Column(if (scrolls) Modifier else Modifier.weight(1f, fill = !inDialog)) {
                    // The field starts at 4 lines and grows with its text up to the free space, then scrolls inside;
                    // with the keyboard up it shrinks first, to 2 lines while the chips still fit.
                    val file = chosen
                    if (file != null) FileCard(file.name, file.size, Modifier.rowPad.padding(top = if (title == null) 16.dp else 0.dp)) { vm.files.chosen.value = null }
                    else Box(Modifier.rowPad.fillMaxWidth().then(if (scrolls) Modifier else Modifier.weight(1f, fill = false))
                        .padding(top = if (title == null) 16.dp else 0.dp)) {
                        PasteImage(text.isEmpty(), onImage = { vm.files.choose(it) }, onRefuse = { result = ((result?.first ?: 0) + 1) to com.pusharmor.app.files.FileUi.PASTE_IMAGE_CLEAR }) {
                            OutlinedTextField(text, { asText = SendAsUrl.afterEdit(text, it, asText); text = it }, modifier = Modifier.fillMaxWidth(), minLines = 4, label = { Text("Message") },
                                shape = RoundedCornerShape(12.dp),
                                colors = OutlinedTextFieldDefaults.colors(focusedContainerColor = ex.tile, unfocusedContainerColor = ex.tile,
                                    focusedBorderColor = cs.primary, unfocusedBorderColor = cs.outline))
                        }
                        // Shown while the box is empty, at its bottom right.
                        if (text.isEmpty()) ChooseFileButton(Modifier.align(Alignment.BottomEnd).padding(end = 8.dp, bottom = 8.dp)) { pickFile.launch(arrayOf("*/*")) }
                    }
                    val counter = file == null && UiText.showCounter(bytes)
                    if (extras) Column(Modifier.onSizeChanged { extrasPx = it.height }) {
                        // The type caption at the left and the counter at the right of it; "Send as text" at the far right, only for a detected URL or phone number.
                        Row(Modifier.padding(start = 32.dp, end = 16.dp).fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                            FlowRow(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                Box(Modifier.align(Alignment.CenterVertically)) { if (file != null) FileCaption() else if (text.isNotEmpty()) TypeCaption(SendAsUrl.effective(text, asText)) }
                                if (counter) Text(UiText.counter(bytes), Modifier.weight(1f).align(Alignment.CenterVertically), style = MaterialTheme.typography.bodySmall, color = cs.error, textAlign = TextAlign.End)
                            }
                            if (file == null && SendAsUrl.offersText(text)) Row(Modifier.heightIn(min = 48.dp).toggleable(asText, role = Role.Checkbox) { asText = it },
                                verticalAlignment = Alignment.CenterVertically) {
                                Checkbox(asText, null)
                                Spacer(Modifier.width(12.dp))
                                Text("Send as text", style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
                            }
                        }
                    } else if (counter) {
                        // The counter does not give way: with the keyboard up it still says why Send is greyed.
                        Text(UiText.counter(bytes), Modifier.padding(start = 32.dp, end = 32.dp, top = 6.dp).fillMaxWidth(),
                            style = MaterialTheme.typography.bodySmall, color = cs.error, textAlign = TextAlign.End)
                    }
                }
                val chips = UiText.sortedByName(others(peers, me?.id).filter { it.pinned && !it.hidden }, ::label)
                if (UiText.noDevicesShown(me != null, chips.size)) Column(Modifier.onSizeChanged { chipsPx = it.height }.rowPad.padding(top = 16.dp).fillMaxWidth()) {
                    Text(UiText.NO_DEVICES_TITLE, style = MaterialTheme.typography.titleMedium)
                    Text(UiText.NO_DEVICES_BODY, Modifier.padding(top = 8.dp), style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
                    Text(UiText.PAIR_FIRST_CTA, Modifier.padding(top = 12.dp), style = MaterialTheme.typography.bodyMedium)
                    FilledTonalButton(onClick = onPair, Modifier.padding(top = 12.dp).heightIn(min = 48.dp)) { Text("Pair a device") }
                } else Column(Modifier.onSizeChanged { chipsPx = it.height }) {
                    SectionHeader(UiText.sendToHeader(sendTo.size, canReceive.size))
                    FlowRow(Modifier.rowPad.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (UiText.showAllChip(showAll, all.size, keyboardUp)) {
                            val on = picked.containsAll(all.map { it.id })
                            DeviceChip(PaIcons.Devices, "All", on, true) { picked.clear(); if (!on) picked.addAll(all.map { it.id }) }
                        }
                        for (p in chips) {
                            val ok = p.inAll
                            if (!UiText.chipVisible(ok && p.id in picked, keyboardUp)) continue
                            DeviceChip(platformIcon(p.platform), UiText.distinctLabel(p, listed), p.id in sendTo, ok, if (ok) null else UiText.status(p).second) {
                                if (!ok) { vm.tapGreyed(); scope.launch { snack.showSnackbar(UiText.brief(UiText.greyedChip(UiText.distinctLabel(p, listed), UiText.status(p).second))) } }
                                else if (p.id in picked) picked.remove(p.id) else picked.add(p.id)
                            }
                        }
                    }
                }
            }
            val running by vm.running.collectAsState()
            // The send runs in the ViewModel: a screen recreated meanwhile keeps its progress and shows its result once.
            LaunchedEffect(Unit) {
                vm.sendDone.collect { r ->
                    if (r != null) {
                        vm.sendDone.value = null
                        if (r.ok) oneOffSave?.let { ids -> oneOffPick = false; oneOffSave = null; vm.g.settings.saveSendTo(ids) }
                        if (r.ok) { asText = false; text = "" } else result = ((result?.first ?: 0) + 1) to r.text
                        onSent(r)
                    }
                }
            }
            // Progress popup over the screen while a send is on its way: the caption and the device name, set at the tap.
            if ("send" in running) Dialog(onDismissRequest = {}, properties = DialogProperties(dismissOnBackPress = false, dismissOnClickOutside = false)) {
                androidx.compose.material3.Surface(shape = MaterialTheme.shapes.extraLarge, color = MaterialTheme.colorScheme.surface) {
                    Column(Modifier.padding(24.dp)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            com.pusharmor.app.ui.theme.BrandTile(40.dp)
                            Text(vm.sendCaption, Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge)
                        }
                        if (vm.sendNames.size > 1) vm.sendNames.forEach { Text(UiText.bulleted(it), Modifier.padding(top = 4.dp), style = MaterialTheme.typography.bodyLarge) }
                        LinearProgressIndicator({ vm.sendStep / 100f }, Modifier.fillMaxWidth().padding(top = 16.dp), color = com.pusharmor.app.ui.theme.BrandGreen)
                        Text(when {
                            vm.sendRetry > 1 -> UiText.tryingAgain(vm.sendRetry)
                            vm.sendStep < com.pusharmor.protocol.engine.SendFlow.Step.ENCRYPTED -> UiText.encryptingFor(vm.sendNames)
                            else -> UiText.sendingTo(vm.sendNames)
                        }, Modifier.padding(top = 4.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
            GreenButton(onClick = {
                // One send per tap: a second tap while the first is on its way does not send twice.
                if (AppViewModel.claim(vm.running, "send")) {
                    if (oneOffPick) oneOffSave = sendTo else scope.launch { vm.g.settings.saveSendTo(sendTo) }
                    vm.sendStep = 0
                    vm.sendRetry = 0
                    vm.sendNames = sendTo.mapNotNull { id -> peers.firstOrNull { it.id == id } }.map { UiText.distinctLabel(it, listed) }
                    val sendType = if (asText) ContentType.TEXT else com.pusharmor.protocol.Detect.type(text)
                    vm.sendCaption = when {
                        chosen != null && vm.sendNames.size > 1 -> UiText.directSendingFileList(chosen!!.name)
                        chosen != null -> UiText.directSendingFile(chosen!!.name, vm.sendNames)
                        vm.sendNames.size > 1 -> UiText.directSendingList(sendType)
                        else -> UiText.directSending(sendType, vm.sendNames)
                    }
                    vm.sendFromScreen(sendTo, text, asText)
                }
            }, text = UiText.sendLabel(sendTo.size, sendTo.singleOrNull()?.let { id -> peers.firstOrNull { it.id == id } }?.let { UiText.distinctLabel(it, listed) }), icon = PaIcons.Send,
                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 16.dp).fillMaxWidth().heightIn(min = 56.dp),
                enabled = sendTo.isNotEmpty() && (chosen != null || (text.isNotEmpty() && bytes <= SizeCap.MAX_CONTENT_BYTES)) && "send" !in running)
        }
        if (shared == null) SnackbarHost(snack, Modifier.align(Alignment.BottomCenter).padding(bottom = 80.dp))
    }
}

/** The main screen's one snackbar for transient messages; null outside it. */
internal val LocalSnackbar = androidx.compose.runtime.staticCompositionLocalOf<SnackbarHostState?> { null }

/** Hides the snackbar on screen when [key] changes, so a note about an earlier action does not sit over new content. */
@Composable
internal fun DismissSnackbarOnChange(state: SnackbarHostState, key: Any?) {
    LaunchedEffect(key) { state.currentSnackbarData?.dismiss() }
}

/** Detected type as quiet supporting text, not a control: "Will be sent as URL". */
@Composable
private fun TypeCaption(type: ContentType) {
    val cs = MaterialTheme.colorScheme
    val icon = when (type) {
        ContentType.URL -> PaIcons.Link
        ContentType.TEL -> PaIcons.Call
        ContentType.TEXT -> PaIcons.Notes
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Icon(icon, null, Modifier.size(16.dp), tint = cs.onSurfaceVariant)
        Text(UiText.typeCaption(type), style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
    }
}

/** One device toggle chip; a device that cannot receive is dimmed and a tap explains why (and refreshes the list). */
@Composable
private fun DeviceChip(icon: ImageVector, name: String, selected: Boolean, enabled: Boolean, status: String? = null, onClick: () -> Unit) {
    val cs = MaterialTheme.colorScheme
    FilterChip(selected = selected && enabled, onClick = onClick,
        modifier = Modifier.alpha(if (enabled) 1f else 0.5f).semantics { if (status != null) contentDescription = UiText.chipLabel(name, status) },
        label = {
            // A name with its ID is cut in the name, so the ID shows whole; the screen reader gets the full name.
            val m = rememberTextMeasurer()
            val style = LocalTextStyle.current
            val max = with(LocalDensity.current) { 240.dp.roundToPx() }
            val shown = remember(name, style, max) { UiText.keepIdCut(name) { s -> m.measure(s, style, maxLines = 1, softWrap = false).size.width <= max } }
            Text(shown, Modifier.widthIn(max = 240.dp).semantics { if (shown != name) contentDescription = name }, maxLines = 1, overflow = TextOverflow.Ellipsis)
        },
        leadingIcon = { Icon(if (selected && enabled) PaIcons.Check else icon, null, Modifier.size(18.dp)) },
        colors = FilterChipDefaults.filterChipColors(containerColor = LocalPaExtra.current.tile, selectedContainerColor = softGreenFill(LocalPaExtra.current.dark),
            selectedLabelColor = softGreenText(LocalPaExtra.current.dark), selectedLeadingIconColor = softGreenText(LocalPaExtra.current.dark)),
        border = FilterChipDefaults.filterChipBorder(enabled = true, selected = selected && enabled, borderColor = cs.outline, selectedBorderColor = Color.Transparent))
}

/** History: filter chips, day groups, newest first, unread rows bold, expanded row actions. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun HistoryScreen(vm: AppViewModel, onPair: () -> Unit = {}, onSend: () -> Unit = {}) {
    val stored by vm.history.collectAsState()
    val rows = remember(stored) { withoutStatus(stored) }
    // Received files: decrypts run only while History shows; its rows follow the download jobs.
    val owner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    androidx.compose.runtime.DisposableEffect(owner) {
        val o = androidx.lifecycle.LifecycleEventObserver { _, e ->
            if (e == androidx.lifecycle.Lifecycle.Event.ON_START) vm.files.setShown(true) else if (e == androidx.lifecycle.Lifecycle.Event.ON_STOP) vm.files.setShown(false)
        }
        owner.lifecycle.addObserver(o)
        onDispose { owner.lifecycle.removeObserver(o); vm.files.setShown(false) }
    }
    LaunchedEffect(stored) { vm.files.refresh() }
    val peers by vm.peers.collectAsState()
    val me by vm.self.collectAsState()
    var chip by rememberSaveable(stateSaver = chipSaver) { mutableStateOf<HistoryFilter.Chip>(HistoryFilter.Chip.All) }
    var dirs by rememberSaveable { mutableStateOf(listOf<String>()) }
    var open by rememberSaveable { mutableStateOf<Long?>(null) }
    // the ids checked in multi-select; empty means the mode is off. Leaving the screen ends it.
    var picked by rememberSaveable { mutableStateOf(listOf<Long>()) }
    var confirmDeleteSel by rememberSaveable { mutableStateOf(false) }
    val historyPrefs by vm.prefs.collectAsState()
    androidx.activity.compose.BackHandler(enabled = picked.isNotEmpty()) { picked = emptyList() }
    DisposableEffect(Unit) { onDispose { picked = emptyList() } }
    // A History name gets its ID only when another device History names, or a paired device, has the same name.
    val named = remember(peers, rows, me) { historyPeers(peers, me?.id, rows) }
    fun nameOf(id: String) = peers.firstOrNull { it.id == id }?.let { UiText.distinctLabel(it, named) + if (it.removed) " (removed)" else "" } ?: "(removed)"
    val view = remember(rows, peers, chip, dirs) { historyView(rows, chip, dirs, ::nameOf) }
    // A delete still pending on other devices: the devices left; a row with none left (removed, logged out) goes.
    val targets = remember(peers) { peers.filter(com.pusharmor.protocol.engine.DeleteSync::isTarget).map { it.id }.toSet() }
    fun notDeleted(h: com.pusharmor.store.HistoryEntity): Set<String> =
        if (h.delReq == null) emptySet() else PendingDeletes.remaining(PendingDeletes.ids(h.delReq), PendingDeletes.ids(h.delOk), targets)
    LaunchedEffect(rows, targets) { if (rows.any { it.delReq != null && notDeleted(it).isEmpty() }) vm.settlePendingDeletes() }
    val bar by vm.deleteBar.collectAsState()
    val eff = view.eff
    val ex = LocalPaExtra.current
    val now = System.currentTimeMillis()
    val flashId by vm.flashRow.collectAsState()
    val state = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val glow = remember { Animatable(0f) }
    var glowId by remember { mutableStateOf<Long?>(null) }
    Column(Modifier.fillMaxSize()) {
        PaTopBar("History")
        if (rows.isEmpty()) {
            // Scrolls when landscape or a large font makes it taller than the screen.
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                val cta = UiText.historyCta(me != null, others(peers, me?.id).count { it.pinned && !it.removed })
                EmptyState({ MessagesIllustration() }, "No messages yet",
                    "Everything you send or receive shows up here. Share a URL from any app to send it to your devices.", top = 110.dp,
                    action = cta?.let { c -> {
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            if (c == UiText.EmptyCta.PAIR) Text(UiText.PAIR_FIRST_CTA, Modifier.padding(bottom = 12.dp),
                                style = MaterialTheme.typography.bodyMedium, textAlign = TextAlign.Center)
                            FilledTonalButton(onClick = if (c == UiText.EmptyCta.PAIR) onPair else onSend, Modifier.heightIn(min = 48.dp)) {
                                Text(if (c == UiText.EmptyCta.PAIR) "Pair a device" else "Send a message")
                            }
                        }
                    } })
            }
            return@Column
        }
        ChipRow(Modifier.padding(top = 4.dp, bottom = 8.dp)) {
            for (c in view.chips) {
                val t = when (c) { HistoryFilter.Chip.All -> "All"; HistoryFilter.Chip.Unknown -> "Unknown"; is HistoryFilter.Chip.PeerChip -> c.name }
                val on = if (c == HistoryFilter.Chip.All) allChipOn(eff, dirs) else eff == c
                PaChip(on, t) { chip = c; if (c == HistoryFilter.Chip.All) dirs = emptyList() }
            }
            PaChip("SENT" in dirs, "Sent") { dirs = toggleDirection(dirs, "SENT") }
            PaChip("RECEIVED" in dirs, "Received") { dirs = toggleDirection(dirs, "RECEIVED") }
        }
        val shown = view.shown
        // Rows that were deleted or filtered away leave the selection; none left ends the mode.
        val shownIds = view.shownIds
        if (picked.any { it !in shownIds }) picked = picked.filter { it in shownIds }
        // Select all, in the rows' checkbox column: empty (none), dash (some), check (all); a tap on none selects all, a tap on some or all clears.
        if (shownIds.isNotEmpty()) Row(Modifier.fillMaxWidth().padding(start = 18.dp, end = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            androidx.compose.material3.TriStateCheckbox(selectAllState(picked, shownIds), { picked = selectAllToggle(picked, shownIds) },
                Modifier.semantics { contentDescription = "Select all" })
            Spacer(Modifier.weight(1f))
            if (picked.isNotEmpty()) FilledTonalButton(onClick = { confirmDeleteSel = true }, Modifier.heightIn(min = 48.dp),
                colors = ButtonDefaults.filledTonalButtonColors(containerColor = MaterialTheme.colorScheme.errorContainer,
                    contentColor = MaterialTheme.colorScheme.onErrorContainer)) { Text(deleteSelectedLabel(picked.size)) }
        }
        if (confirmDeleteSel && picked.isNotEmpty()) AlertDialog(onDismissRequest = { confirmDeleteSel = false },
            title = { Text(deleteSelectedTitle(picked.size)) }, text = { Text(UiText.deleteSelectedBody(historyPrefs?.get(Settings.K.SYNC_DELETIONS) ?: true)) },
            confirmButton = { TextButton(onClick = { vm.deleteHistory(picked); picked = emptyList(); confirmDeleteSel = false }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { confirmDeleteSel = false }) { Text("Cancel") } })
        // A delete in several del calls: how far it is, and the step.
        bar?.let { b ->
            Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 4.dp)) {
                LinearProgressIndicator({ b.done }, Modifier.fillMaxWidth(), color = com.pusharmor.app.ui.theme.BrandGreen)
                Text(b.caption, Modifier.padding(top = 4.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        val days = view.days
        // A row just sent from the Send tab: scrolled to and flashed once; a filter that hides it is cleared.
        LaunchedEffect(flashId, shown) {
            val id = flashId ?: return@LaunchedEffect
            if (rows.none { it.id == id }) return@LaunchedEffect // not loaded yet; runs again when it is
            if (shown.none { it.id == id }) { chip = HistoryFilter.Chip.All; dirs = emptyList(); return@LaunchedEffect }
            vm.flashRow.value = null
            val idx = historyItemIndex(days.values.map { g -> g.map { it.id } }, id)
            scope.launch {
                state.scrollToItem(maxOf(0, idx - 1))
                if (animationsOn(context)) { glowId = id; glow.snapTo(0f); glow.animateTo(1f, tween(150)); glow.animateTo(0f, tween(450)); glowId = null }
            }
        }
        // A filter with no matching rows: gray centered text in place of the list.
        if (shown.isEmpty()) Box(Modifier.weight(1f).fillMaxWidth().padding(16.dp), contentAlignment = Alignment.Center) {
            Text(NO_MATCHING, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        }
        else LazyColumn(Modifier.weight(1f), state = state, contentPadding = PaddingValues(bottom = 16.dp)) {
            for ((day, group) in days) {
                item(key = "day-$day") {
                    val l = UiText.dayLabel(group.first().at, now)
                    Text(l, Modifier.padding(start = 32.dp, end = 16.dp, top = 20.dp, bottom = 8.dp).semantics { contentDescription = l; heading() },
                        style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                itemsIndexed(group, key = { _, h -> h.id }) { i, h ->
                    val fill = if (open == h.id) ex.expandedRow else ex.tile
                    val left = notDeleted(h)
                    HistoryRow(vm, h, open == h.id, picked.isNotEmpty(), h.id in picked, { picked = toggleSelected(picked, h.id) }, ::nameOf,
                        if (left.isEmpty()) null else UiText.notDeletedOn(left.map(::nameOf)),
                        Modifier.padding(top = if (i > 0) 2.dp else 0.dp).groupItem(i, group.size,
                            if (glowId == h.id) lerp(fill, MaterialTheme.colorScheme.secondaryContainer, glow.value) else fill)) { open = toggleOpenRow(open, h.id) }
                }
            }
        }
    }
}

/** History with a filter on and no row that matches it. */
internal const val NO_MATCHING = "No matching messages"

/** What History shows: the chip in effect, the chips, the shown rows and their day groups. */
internal class HistoryView(
    val eff: HistoryFilter.Chip,
    val chips: List<HistoryFilter.Chip>,
    val shown: List<com.pusharmor.store.HistoryEntity>,
    val shownIds: Set<Long>,
    val days: Map<java.time.LocalDate, List<com.pusharmor.store.HistoryEntity>>,
)

/** The Sent and Received chips are independent toggles; with neither on, every direction shows. */
internal fun toggleDirection(dirs: List<String>, d: String): List<String> = if (d in dirs) dirs - d else dirs + d

/** The All chip is on when no device chip and neither direction is chosen; so choosing Sent or Received turns it off and clearing both turns it on. */
internal fun allChipOn(eff: HistoryFilter.Chip, dirs: List<String>): Boolean = eff == HistoryFilter.Chip.All && dirs.isEmpty()

/** Computes [HistoryView] once per change of rows, devices, or filters (the screen remembers it). */
internal fun historyView(rows: List<com.pusharmor.store.HistoryEntity>, chip: HistoryFilter.Chip, dirs: List<String>, nameOf: (String) -> String): HistoryView {
    val frows = rows.map { HistoryFilter.Row(it.peerId, it.direction == "RECEIVED") }
    // The chosen chip stays in effect even when no row matches it: History then says "No matching messages".
    // A device chip is the one shown now, with the device's current name.
    val chips = HistoryFilter.chips(frows, chip, nameOf)
    val eff = (chip as? HistoryFilter.Chip.PeerChip)?.let { c -> chips.firstOrNull { it is HistoryFilter.Chip.PeerChip && it.peerId == c.peerId } } ?: chip
    val shown = rows.filter { HistoryFilter.matches(HistoryFilter.Row(it.peerId, it.direction == "RECEIVED"), eff) && (dirs.isEmpty() || it.direction in dirs) }
    return HistoryView(eff, chips, shown, shown.map { it.id }.toSet(), shown.groupBy { UiText.day(it.at) })
}

/** Tapping the open History row closes it; tapping another opens that one. */
internal fun toggleOpenRow(open: Long?, id: Long): Long? = if (open == id) null else id

/** Multi-select: a long-press or tap toggles [id]; the mode is on while the list is not empty. */
internal fun toggleSelected(picked: List<Long>, id: Long): List<Long> = if (id in picked) picked - id else picked + id

/** The select-all box: off with none picked, on with every shown row picked, else the dash. */
internal fun selectAllState(picked: List<Long>, shown: Set<Long>): androidx.compose.ui.state.ToggleableState = when {
    picked.isEmpty() -> androidx.compose.ui.state.ToggleableState.Off
    shown.all { it in picked } -> androidx.compose.ui.state.ToggleableState.On
    else -> androidx.compose.ui.state.ToggleableState.Indeterminate
}

/** A tap on select all: every shown row when none are picked; none when some or all are picked (the mode ends). */
internal fun selectAllToggle(picked: List<Long>, shown: Set<Long>): List<Long> = if (picked.isNotEmpty()) emptyList() else shown.toList()

/** "Delete 1 selected", "Delete 3 selected". */
internal fun deleteSelectedLabel(n: Int): String = "Delete $n selected"

/** The confirm title: "Delete 1 message?", "Delete 3 messages?". */
internal fun deleteSelectedTitle(n: Int): String = if (n == 1) "Delete 1 message?" else "Delete $n messages?"

/** LazyColumn index of History row [id], given the row ids of each day group under its day header. */
internal fun historyItemIndex(days: List<List<Long>>, id: Long): Int {
    var idx = 0
    for (g in days) {
        val i = g.indexOf(id)
        if (i >= 0) return idx + 1 + i
        idx += 1 + g.size
    }
    return 0
}

/** False when the system animator duration scale is 0 (animations off or reduced motion). */
internal fun animationsOn(ctx: android.content.Context): Boolean =
    android.provider.Settings.Global.getFloat(ctx.contentResolver, android.provider.Settings.Global.ANIMATOR_DURATION_SCALE, 1f) != 0f

/** One row of filter chips that scrolls sideways, so a long device name never wraps Sent or Received onto a second line. */
@Composable
internal fun ChipRow(modifier: Modifier = Modifier, content: @Composable RowScope.() -> Unit) {
    val scroll = rememberScrollState()
    Row(modifier.fillMaxWidth().edgeFade(scroll).horizontalScroll(scroll).padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp), content = content)
}

/** Saves the History device filter through a rotation. */
internal val chipSaver = listSaver<HistoryFilter.Chip, String>(
    save = { c -> when (c) { HistoryFilter.Chip.All -> listOf("all"); HistoryFilter.Chip.Unknown -> listOf("unknown"); is HistoryFilter.Chip.PeerChip -> listOf("peer", c.peerId, c.name) } },
    restore = { l -> when (l[0]) { "unknown" -> HistoryFilter.Chip.Unknown; "peer" -> HistoryFilter.Chip.PeerChip(l[1], l[2]); else -> HistoryFilter.Chip.All } },
)

@Composable
internal fun PaChip(selected: Boolean, text: String, onClick: () -> Unit) {
    val cs = MaterialTheme.colorScheme
    FilterChip(selected = selected, onClick = onClick, label = { Text(text, maxLines = 1, softWrap = false, overflow = TextOverflow.Ellipsis) },
        leadingIcon = if (selected) { { Icon(PaIcons.Check, null, Modifier.size(18.dp)) } } else null,
        colors = FilterChipDefaults.filterChipColors(containerColor = LocalPaExtra.current.tile, selectedContainerColor = cs.secondaryContainer),
        border = FilterChipDefaults.filterChipBorder(enabled = true, selected = selected, borderColor = cs.outline, selectedBorderColor = Color.Transparent))
}

private val CONTENT_TYPES = setOf("url", "text", "tel", com.pusharmor.protocol.engine.HistoryRow.UNKNOWN, com.pusharmor.protocol.engine.HistoryRow.FILE)

/** Shown in place of a message whose type this version does not know. */
internal const val UNKNOWN_TYPE_TEXT = "Unknown message type, please update"

/** Device status rows (logged in, logged out, rejected): History lists none; those an older version stored stay in the database. */
private val STATUS_TYPES = setOf("logged_in", "logged_out", "denied")

internal fun withoutStatus(rows: List<com.pusharmor.store.HistoryEntity>) = rows.filter { it.type !in STATUS_TYPES }

@Composable
@OptIn(ExperimentalFoundationApi::class)
private fun HistoryRow(vm: AppViewModel, h: com.pusharmor.store.HistoryEntity, expanded: Boolean, selecting: Boolean, checked: Boolean,
                       onSelect: () -> Unit, nameOf: (String) -> String, notDeleted: String?,
                       modifier: Modifier, onOpen: () -> Unit) {
    val context = LocalContext.current
    val cs = MaterialTheme.colorScheme
    val event = h.type !in CONTENT_TYPES
    val unknown = h.type == com.pusharmor.protocol.engine.HistoryRow.UNKNOWN
    val file = com.pusharmor.app.files.ReceivedFiles.fileOf(h)
    val fileRow = if (file != null) vm.files.rows.collectAsState().value[h.id] else null
    val unread = !h.read && !event
    val results = if (h.direction == "SENT") h.toRow().results else emptyMap()
    val copyId: (String) -> Unit = { id -> vm.message.value = UiText.deviceIdCopyResult(com.pusharmor.app.notify.ActionActivity.copy(context, UiText.shortDeviceId(id))) }
    val who = h.peerId?.let { nameOf(it) } ?: if (h.direction == "SENT") UiText.sentTitle(results, nameOf) else "Unknown sender"
    val time = DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(h.at))
    val body = when (h.type) {
        "unreadable" -> com.pusharmor.app.notify.Notifier.COULD_NOT_READ + if (h.count > 1) " (${h.count})" else ""
        "invalid" -> "Invalid message received" + if (h.count > 1) " (${h.count})" else ""
        "denied" -> "Rejected this device"
        "logged_out" -> "Logged out"
        "logged_in" -> "Logged in"
        com.pusharmor.protocol.engine.HistoryRow.UNKNOWN -> UNKNOWN_TYPE_TEXT
        else -> h.content.orEmpty()
    }
    // Unread: bold text, no dot, so the time column stays aligned (F32).
    val weight = if (unread) FontWeight.Bold else FontWeight.Normal
    Column(modifier.combinedClickable(role = Role.Button, onLongClick = onSelect) { if (selecting) onSelect() else { onOpen(); vm.markRead(h.id) } }
        .semantics {
            val st = listOfNotNull(if (unread) "Unread" else null, if (selecting) (if (checked) "Selected" else "Not selected") else h.content?.takeIf { !unknown }?.let { if (expanded) "Expanded" else "Collapsed" })
            if (st.isNotEmpty()) stateDescription = st.joinToString(", ")
        }) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp), horizontalArrangement = Arrangement.spacedBy(16.dp)) {
            if (selecting) Checkbox(checked = checked, onCheckedChange = null, modifier = Modifier.align(Alignment.CenterVertically))
            if (event) Box(Modifier.size(40.dp), Alignment.Center) {
                Icon(when (h.type) { "logged_out" -> PaIcons.Pause; "logged_in" -> PaIcons.Check; else -> PaIcons.Info }, null, tint = cs.onSurfaceVariant)
            } else if (fileRow?.image == true && fileRow.plain != null) FileThumb(fileRow.plain, fileRow.name)
            else IconTile(when {
                h.direction == "SENT" -> PaIcons.NorthEast
                file != null -> fileIcon(file.name)
                h.type == "url" -> PaIcons.Link
                h.type == "tel" -> PaIcons.Call
                else -> PaIcons.Notes
            })
            Column(Modifier.weight(1f)) {
                if (event) {
                    // A large font puts the time on its own line, so the text keeps the full width.
                    if (LocalDensity.current.fontScale >= 1.3f) {
                        Text(time, Modifier.padding(top = 10.dp), style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                        Text(body, style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
                    } else Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(body, Modifier.weight(1f).padding(top = 10.dp), style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
                        Text(time, Modifier.padding(top = 10.dp), style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                    }
                    if (h.peerId != null) Text(who, if (selecting) Modifier else Modifier.combinedClickable(onClickLabel = UiText.COPY_DEVICE_ID, onLongClick = onSelect) { h.peerId?.let(copyId) },
                        style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        // A single device (sender, or the one recipient) copies its ID; "Sent to N devices" names none.
                        val whoId = h.peerId ?: results.keys.singleOrNull()
                        KeepIdText(who, MaterialTheme.typography.bodyMedium.copy(fontWeight = weight, color = cs.onSurfaceVariant),
                            Modifier.weight(1f).then(if (whoId != null && !selecting) Modifier.combinedClickable(onClickLabel = UiText.COPY_DEVICE_ID, onLongClick = onSelect) { copyId(whoId) } else Modifier))
                        Text(time, Modifier.padding(start = 8.dp), style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant)
                    }
                    // A delete still pending on other devices: the text struck through, and where it is left.
                    val style = MaterialTheme.typography.bodyLarge.copy(fontWeight = weight,
                        textDecoration = if (notDeleted != null) androidx.compose.ui.text.style.TextDecoration.LineThrough else null)
                    val hc = h.content
                    when {
                        unknown -> Row(verticalAlignment = Alignment.CenterVertically) {
                            Icon(PaIcons.Cancel, null, Modifier.size(18.dp), tint = cs.error)
                            Text(body, Modifier.padding(start = 4.dp), style = style, color = cs.error, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                        file != null -> FileRowBody(vm, h, file, style, System.currentTimeMillis(), expanded)
                        expanded && hc != null && messageKind(h.type, hc) == MessageKind.TEXT -> TextBox(hc, style)
                        expanded && hc != null -> SelectionContainer { Text(hc, style = style) }
                        h.type == "url" -> MiddleEllipsisText(body, style, Modifier.fillMaxWidth())
                        h.type == "tel" -> Text(body, style = style, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        else -> Text(body, style = style, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    if (notDeleted != null) Text(notDeleted, style = MaterialTheme.typography.bodySmall, color = cs.error)
                }
            }
        }
        // A send to 2 or more devices: the Recipients line just above the actions; it starts closed each time the row opens.
        if (expanded && !selecting && results.size > 1) Recipients(results, nameOf, copyId)
        if (expanded && !selecting && fileRow?.status == com.pusharmor.app.files.FileUi.Status.Ready) FileActions(vm, fileRow)
        val hc = h.content
        if (expanded && !selecting && hc != null && !unknown && file == null) {
            val kind = messageKind(h.type, hc)
            var reading by rememberSaveable(h.id) { mutableStateOf(false) }
            val saver = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("text/plain")) { uri ->
                if (uri != null) {
                    val err = runCatching { context.contentResolver.openOutputStream(uri)?.use { it.write(hc.toByteArray(Charsets.UTF_8)) } ?: throw java.io.IOException("no stream") }.exceptionOrNull()
                    vm.message.value = if (err == null) "Saved." else com.pusharmor.net.ErrorText.text(UiText.UNABLE_SAVE_MESSAGE, UiText.saveReason(err))
                }
            }
            if (reading) ReadDialog(hc) { reading = false }
            MessageActions {
                for (label in historyActionLabels(kind)) when (label) {
                    "View" -> MessageAction("View", PaIcons.Article) { reading = true }
                    "Copy" -> MessageAction("Copy", PaIcons.ContentCopy) {
                        vm.message.value = UiText.copyResult(com.pusharmor.app.notify.ActionActivity.copy(context, hc))
                    }
                    "Open" -> com.pusharmor.protocol.UrlCheck.parse(hc)?.let { u ->
                        MessageAction("Open", PaIcons.OpenInNew) { startOrToast(context, Intent(Intent.ACTION_VIEW, Uri.parse(u.href)).addCategory(Intent.CATEGORY_BROWSABLE)) { vm.message.value = it } }
                    }
                    "Call" -> MessageAction("Call", PaIcons.Call) { startOrToast(context, Intent(Intent.ACTION_DIAL, Uri.parse("tel:" + Uri.encode(hc))), NO_APP_DIAL) { vm.message.value = it } }
                    "Share" -> MessageAction("Share", PaIcons.Share) {
                        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, hc), null))
                    }
                    "Save" -> MessageAction("Save", PaIcons.Save) { saver.launch(messageFileName(h.at)) }
                }
            }
        }
    }
}

/**
 * The "Recipients" line of an opened sent row: its own button (with a chevron) that shows or hides the devices, one
 * per line, each with "Sent" or "Failed". A tap on it toggles only the list; the list goes when the row closes.
 */
@Composable
private fun Recipients(results: Map<String, String>, nameOf: (String) -> String, copyId: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val cs = MaterialTheme.colorScheme
    val style = MaterialTheme.typography.bodyMedium
    Column(Modifier.fillMaxWidth().padding(start = 72.dp, end = 16.dp, bottom = 8.dp)) {
        Row(Modifier.heightIn(min = 48.dp).clickable(role = Role.Button) { open = !open }.semantics { stateDescription = if (open) "Expanded" else "Collapsed" },
            verticalAlignment = Alignment.CenterVertically) {
            Text(RECIPIENTS, style = style, color = cs.onSurfaceVariant)
            Icon(if (open) PaIcons.ExpandLess else PaIcons.ExpandMore, null, Modifier.padding(start = 4.dp).size(20.dp), tint = cs.onSurfaceVariant)
        }
        if (open) for ((id, word) in results) Row(Modifier.fillMaxWidth().clickable(onClickLabel = UiText.COPY_DEVICE_ID) { copyId(id) }.padding(bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            KeepIdText(nameOf(id), style.copy(color = cs.onSurface), Modifier.weight(1f))
            Text(recipientStatus(word), Modifier.padding(start = 8.dp), style = style, color = cs.onSurfaceVariant)
        }
    }
}

internal const val RECIPIENTS = "Recipients"

/** A device's status in the Recipients list: "Sent" when it got the message, else "Failed". */
internal fun recipientStatus(word: String): String = if (word == "sent") "Sent" else "Failed"

/** One line; a name with its ID that does not fit is cut in the name, so the ID shows whole; the screen reader gets the full text. */
@Composable
internal fun KeepIdText(text: String, style: androidx.compose.ui.text.TextStyle, modifier: Modifier = Modifier) {
    val m = rememberTextMeasurer()
    BoxWithConstraints(modifier) {
        val max = constraints.maxWidth
        val shown = remember(text, max, style) { UiText.keepIdCut(text) { s -> m.measure(s, style, maxLines = 1, softWrap = false).size.width <= max } }
        Text(shown, Modifier.semantics { if (shown != text) contentDescription = text }, style = style, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** The opened text message: its first [TEXT_BOX_LINES] lines, in a box that scrolls when the text is longer. */
@Composable
private fun TextBox(text: String, style: androidx.compose.ui.text.TextStyle) {
    // From the font size: a large font scales sizes non-linearly, and the line height follows the font size, not the curve.
    val lineDp = with(LocalDensity.current) { style.fontSize.toDp() } * (style.lineHeight.value / style.fontSize.value)
    Box(Modifier.fillMaxWidth().heightIn(max = lineDp * TEXT_BOX_LINES).verticalScroll(rememberScrollState())) {
        SelectionContainer { Text(text, style = style) }
    }
}

/** Near-full-screen reader with only a close button; the text is selectable so part of it can be copied. */
@Composable
private fun ReadDialog(text: String, onClose: () -> Unit) {
    // The dialog sizes itself from the screen size, which on Android 15 includes the system bars, so a window
    // that fits them is clipped at the bottom. A window under the bars with the insets as padding is not.
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Surface(Modifier.fillMaxSize().safeDrawingPadding().padding(12.dp), shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.surface) {
            Column {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                    IconButton(onClick = onClose) { Icon(PaIcons.Close, "Close") }
                }
                Box(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 8.dp)) {
                    val base = MaterialTheme.typography.bodyLarge
                    SelectionContainer { Text(text, style = base.copy(fontSize = base.fontSize * 1.5f, lineHeight = base.lineHeight * 1.5f)) }
                }
            }
        }
    }
}

/** Outlined action chip (History Copy and Share; Settings Log out and Delete account); [error] paints it red. */
@Composable
private fun RowAction(text: String, icon: ImageVector, enabled: Boolean = true, error: Boolean = false, onClick: () -> Unit) {
    val cs = MaterialTheme.colorScheme
    AssistChip(onClick = onClick, label = { Text(text) }, enabled = enabled,
        leadingIcon = { Icon(icon, null, Modifier.size(18.dp)) },
        colors = AssistChipDefaults.assistChipColors(containerColor = LocalPaExtra.current.tile, leadingIconContentColor = if (error) cs.error else cs.primary,
            labelColor = if (error) cs.error else cs.onSurface),
        border = AssistChipDefaults.assistChipBorder(enabled = enabled, borderColor = cs.outline))
}

/** Buttons per row when [n] buttons wrap and [fit] fit a row: the same number of rows, filled evenly (4 at 3 per row gives 2 and 2, not 3 and 1). */
internal fun balancedPerRow(n: Int, fit: Int): Int = if (n <= 0 || fit <= 0) 1 else (n + (n + fit - 1) / fit - 1) / ((n + fit - 1) / fit)

/** The actions of an opened History message: equal-width buttons in one row, or in equal-width rows when the widest does not fit. */
@Composable
internal fun MessageActions(content: @Composable () -> Unit) {
    Layout(content, Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 8.dp)) { ms, c ->
        val gap = 8.dp.roundToPx()
        val need = ms.maxOfOrNull { it.maxIntrinsicWidth(c.maxHeight) } ?: 0
        val perRow = balancedPerRow(ms.size, ((c.maxWidth + gap) / (need + gap)).coerceIn(1, ms.size.coerceAtLeast(1)))
        val w = ((c.maxWidth - (perRow - 1) * gap) / perRow).coerceAtLeast(0)
        val ps = ms.map { it.measure(Constraints(minWidth = w, maxWidth = w, maxHeight = c.maxHeight)) }
        val rows = ps.chunked(perRow)
        val heights = rows.map { r -> r.maxOf { it.height } }
        layout(c.maxWidth, heights.sum() + (rows.size - 1).coerceAtLeast(0) * gap) {
            var y = 0
            rows.forEachIndexed { i, r ->
                r.forEachIndexed { j, p -> p.placeRelative(j * (w + gap), y) }
                y += heights[i] + gap
            }
        }
    }
}

/** One History message action: the outlined chip look with less side padding, its icon and label centered. */
@Composable
internal fun MessageAction(text: String, icon: ImageVector, onClick: () -> Unit) {
    val cs = MaterialTheme.colorScheme
    Surface(onClick = onClick, modifier = Modifier.semantics { role = Role.Button }, shape = AssistChipDefaults.shape,
        color = LocalPaExtra.current.tile, border = BorderStroke(1.dp, cs.outline)) {
        Row(Modifier.heightIn(min = 32.dp).padding(horizontal = 6.dp), horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            verticalAlignment = Alignment.CenterVertically) {
            Icon(icon, null, Modifier.size(18.dp), tint = cs.primary)
            Text(text, style = MaterialTheme.typography.labelLarge, color = cs.onSurface, maxLines = 1, softWrap = false)
        }
    }
}

/** A plain settings row (no icon tile); [onClick] null makes it static text. */
@Composable
internal fun SettingRow(title: String, sub: String? = null, modifier: Modifier, color: Color = Color.Unspecified, value: String? = null,
                       valueColor: Color? = null, trailing: (@Composable () -> Unit)? = null, clickLabel: String? = null, onClick: (() -> Unit)?) {
    Row(modifier.heightIn(min = 56.dp).then(if (onClick != null) Modifier.clickable(onClickLabel = clickLabel, onClick = onClick) else Modifier)
        .padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = color)
            sub?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
        }
        // The current value sits on the right, like a switch or an icon.
        value?.let { Spacer(Modifier.width(16.dp)); Text(it, style = MaterialTheme.typography.bodyMedium, color = valueColor ?: MaterialTheme.colorScheme.onSurfaceVariant) }
        trailing?.let { Spacer(Modifier.width(16.dp)); it() }
    }
}

/** Settings (section 8): one group per section. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(vm: AppViewModel, onDeleteAccount: () -> Unit, onSignedOut: () -> Unit, onBack: (() -> Unit)? = null, signedIn: Boolean = true) {
    val prefs by vm.prefs.collectAsState()
    val context = LocalContext.current
    val me by vm.self.collectAsState()
    var confirmDelete by rememberSaveable { mutableStateOf(false) }
    val running by vm.running.collectAsState()
    var pickDays by rememberSaveable { mutableStateOf(false) }
    var pickFile by rememberSaveable { mutableStateOf<String?>(null) }
    var pickTheme by rememberSaveable { mutableStateOf(false) }
    var pickPush by rememberSaveable { mutableStateOf(false) }
    var getApp by rememberSaveable { mutableStateOf(false) }
    // Read again on each return to the app, so a UnifiedPush app installed meanwhile is offered.
    val tick = resumeTick()
    val google = vm.g.push.hasPlayServices
    val apps = remember(tick) { UnifiedPushSupport.distributors(context).map { it to UnifiedPushSupport.appName(context, it) } }
    val pushNow = pushCurrent(prefs?.get(Settings.K.PUSH_TYPE), google, remember(tick, prefs) { UnifiedPushSupport.saved(context) })
    fun pushName(o: String?): String = pushMethodName(o, apps)
    // Choose on the main screen's banner: the Push method choice opens once.
    val openPush by vm.openPushMethod.collectAsState()
    LaunchedEffect(openPush) { if (openPush) { vm.openPushMethod.value = false; pickPush = true } }
    val themePref = ThemePref.parse(prefs?.get(Settings.K.THEME))
    fun b(k: androidx.datastore.preferences.core.Preferences.Key<Boolean>, d: Boolean) = prefs?.get(k) ?: d
    val cs = MaterialTheme.colorScheme
    val days = prefs?.get(Settings.K.HISTORY_DAYS) ?: 30
    val pad = Modifier.padding(horizontal = 16.dp)
    val external: @Composable () -> Unit = { Icon(PaIcons.OpenInNew, null, tint = cs.onSurfaceVariant) }
    Column(Modifier.fillMaxSize()) {
        PaTopBar("Settings", navigationIcon = { onBack?.let { IconButton(onClick = it) { Icon(PaIcons.ArrowBack, "Back") } } })
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            if (signedIn) {
                SectionHeader("Device name")
                GroupedList(listOf<@Composable (Modifier) -> Unit> { m ->
                    NameEditRow(me?.name?.let(DeviceName::display) ?: "", m, me?.let { "Device ID: ${UiText.shortDeviceId(it.id)}" },
                        onCopy = { me?.let { vm.message.value = UiText.deviceIdCopyResult(com.pusharmor.app.notify.ActionActivity.copy(context, UiText.shortDeviceId(it.id))) } },
                        taken = { UiText.nameTaken(it, others(vm.peers.value, me?.id)) }, onError = { vm.message.value = it }) { vm.rename(it) }
                })
            }
            SectionHeader("Appearance")
            GroupedList(listOf<@Composable (Modifier) -> Unit> { m ->
                SettingRow("Theme", modifier = m, value = themePref.label) { pickTheme = true }
            })
            // Logged out: only what needs no account and no device.
            if (!signedIn) return@Column
            SectionHeader("Sending")
            GroupedList(listOf<@Composable (Modifier) -> Unit>(
                { m -> SwitchRow("Show an \"All\" button when choosing devices", b(Settings.K.SHOW_ALL, true), modifier = m.then(pad)) { vm.setPref(Settings.K.SHOW_ALL, it) } },
            ))
            SectionHeader("Notifications")
            GroupedList(buildList<@Composable (Modifier) -> Unit> {
                add { m ->
                    SettingRow("System notification settings", "Choose whether PushArmor can notify you, and set its sound, vibration, and pop-up style.",
                        modifier = m, trailing = external) {
                        safeStart(context, Intent(SysSettings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(SysSettings.EXTRA_APP_PACKAGE, context.packageName))
                    }
                }
                add { m ->
                    SwitchRow("Allow message content in notifications", b(Settings.K.SHOW_CONTENT, true), sub = "When off, every notification shows \"New message from\" and the device name, with no content.",
                        modifier = m.then(pad)) { vm.setPref(Settings.K.SHOW_CONTENT, it) }
                }
                add { m ->
                    SwitchRow("Allow message content on lock screen", b(Settings.K.LOCK_SCREEN, true), enabled = b(Settings.K.SHOW_CONTENT, true),
                        sub = "When off, the lock screen shows only \"New message\".", modifier = m.then(pad)) { vm.setPref(Settings.K.LOCK_SCREEN, it) }
                }
                // Received messages: what a notification tap does.
                add { m ->
                    SwitchRow("Tapping a URL notification opens the URL", b(Settings.K.TAP_OPENS_LINK, true),
                        sub = "When off, tapping opens the message in PushArmor, so you can check the URL first.", modifier = m.then(pad)) { vm.setPref(Settings.K.TAP_OPENS_LINK, it) }
                }
                add { m ->
                    SettingRow("System lock screen settings", "Choose what Android shows on your lock screen for all apps, including PushArmor messages.",
                        modifier = m, trailing = external) {
                        safeStart(context, Intent("android.settings.NOTIFICATION_SETTINGS"))
                    }
                }
                add { m ->
                    SwitchRow("Allow sending messages to watch", b(Settings.K.WATCH, true), sub = "When off, nothing is sent to your watch.",
                        modifier = m.then(pad)) { vm.setPref(Settings.K.WATCH, it) }
                }
                add { m -> SettingRow("Push method", modifier = m, value = pushName(pushNow),
                    valueColor = if (pushName(pushNow) == UiText.PUSH_NONE_AVAILABLE) cs.error else null) { pickPush = true } }
            })
            SectionHeader("Files")
            Text(com.pusharmor.app.files.FileUi.HELPER, Modifier.padding(start = 32.dp, end = 16.dp, bottom = 8.dp),
                style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
            val fu = com.pusharmor.app.files.FileUi
            Text(fu.AUTO_HELPER, Modifier.padding(start = 32.dp, end = 16.dp, bottom = 8.dp),
                style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
            GroupedList(listOf<@Composable (Modifier) -> Unit>(
                { m -> SettingRow(fu.ON_WIFI, modifier = m, value = fu.pickerLabel(fu.picker(prefs?.get(Settings.K.FILE_WIFI)))) { pickFile = "wifi" } },
                { m -> SettingRow(fu.ON_MOBILE, modifier = m, value = fu.pickerLabel(fu.picker(prefs?.get(Settings.K.FILE_MOBILE)))) { pickFile = "mobile" } },
                { m -> SettingRow(fu.STORAGE_TITLE, fu.STORAGE_HELPER, modifier = m, value = fu.storageLabel(fu.storageLimit(prefs?.get(Settings.K.FILE_STORAGE), vm.g.files.totalBytes()))) { pickFile = "storage" } },
            ))
            SectionHeader("History")
            GroupedList(listOf<@Composable (Modifier) -> Unit>(
                { m -> SettingRow("Delete messages older than", modifier = m, value = UiText.days(days)) { pickDays = true } },
                { m -> SwitchRow("Sync deletions", b(Settings.K.SYNC_DELETIONS, true), sub = "Manually deleting on this device will also delete on your other devices.",
                    modifier = m.then(pad)) { vm.setPref(Settings.K.SYNC_DELETIONS, it) } },
            ))
            SectionHeader("Account")
            me?.email?.let { email ->
                // Dim label, then the email on its own line; a long address ends in an ellipsis.
                GroupedList(listOf<@Composable (Modifier) -> Unit> { m ->
                    Column(m.heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 8.dp)) {
                        Text("Logged in as", style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
                        Text(email, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (email.endsWith("@privaterelay.appleid.com")) Text(UiText.APPLE_RELAY_HINT,
                            style = MaterialTheme.typography.bodyMedium, color = cs.onSurfaceVariant)
                    }
                })
            }
            // Wraps to two lines at a large font instead of squeezing both buttons; centred, Delete account on the left.
            FlowRow(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally),
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                RowAction("Delete account", PaIcons.Delete, error = true) { confirmDelete = true }
                RowAction("Log out", PaIcons.Logout, enabled = "logout" !in running) { vm.signOut(onSignedOut) }
            }
            // Log out on a slow or missing connection: a progress bar and the logout step, under the buttons.
            if ("logout" in running) StepBar(vm, Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp))
            // Tap copies just the number; the button role and label name the action for TalkBack.
            Text(UiText.version(BuildConfig.VERSION_NAME),
                Modifier.fillMaxWidth().heightIn(min = 48.dp).wrapContentHeight(Alignment.CenterVertically)
                    .clickable(onClickLabel = UiText.COPY_VERSION, role = Role.Button) {
                        // Logged out, Settings has no snackbar, and the sign-in screens show vm.message as an error: a Toast.
                        val msg = UiText.copyResult(com.pusharmor.app.notify.ActionActivity.copy(context, BuildConfig.VERSION_NAME))
                        if (signedIn) vm.message.value = msg else toast(context, msg)
                    }.padding(horizontal = 16.dp, vertical = 12.dp),
                style = MaterialTheme.typography.bodySmall, color = cs.onSurfaceVariant, textAlign = TextAlign.Center)
        }
    }
    if (pickDays) ChoiceDialog("Delete messages older than", listOf(1, 7, 14, 30, 90, 180, 365), days, { UiText.days(it) }, onDismiss = { pickDays = false }) {
        vm.setPref(Settings.K.HISTORY_DAYS, it)
    }
    pickFile?.let { which ->
        val fu = com.pusharmor.app.files.FileUi
        if (which == "storage") {
            ChoiceDialog(fu.STORAGE_TITLE, fu.storageOptions(vm.g.files.totalBytes()), fu.storageLimit(prefs?.get(Settings.K.FILE_STORAGE), vm.g.files.totalBytes()),
                fu::storageLabel, onDismiss = { pickFile = null }) { vm.setFileStorage(it) }
        } else {
            val key = if (which == "wifi") Settings.K.FILE_WIFI else Settings.K.FILE_MOBILE
            ChoiceDialog(if (which == "wifi") fu.ON_WIFI else fu.ON_MOBILE, com.pusharmor.protocol.FileRules.PICKER_SIZES.toList(), fu.picker(prefs?.get(key)),
                fu::pickerLabel, onDismiss = { pickFile = null }) { vm.setPref(key, it) }
        }
    }
    if (pickTheme) ChoiceDialog("Theme", ThemePref.entries, themePref, { it.label }, note = "Dark uses a true black background.",
        onDismiss = { pickTheme = false }) { vm.setTheme(it) }
    if (pickPush) ChoiceDialog("Push method", pushOptions(google, apps), pushNow ?: "", ::pushName, note = UiText.UNIFIEDPUSH_NOTE,
        extra = { TextButton(onClick = { getApp = true }) { Text(UiText.GET_PUSH_APP) } },
        onDismiss = { pickPush = false }) { if (pushPickRuns(it, pushNow, prefs?.get(Settings.K.PUSH_TOKEN))) vm.choosePush(it) }
    if (getApp) GetPushAppDialog(vm) { getApp = false }
    if (confirmDelete) DeleteAccountDialog(onConfirm = { confirmDelete = false; onDeleteAccount() }) { confirmDelete = false }
}

/**
 * Standard single-choice dialog: radio rows, each row the tap target; OK applies the choice, Cancel keeps the old one.
 * The choice is kept by its index, so it stays through a rotation.
 */
@Composable
internal fun <T> ChoiceDialog(title: String, options: List<T>, current: T, label: (T) -> String, note: String? = null,
                              extra: (@Composable () -> Unit)? = null, onDismiss: () -> Unit, onChoose: (T) -> Unit) {
    var picked by rememberSaveable { mutableIntStateOf(options.indexOf(current)) }
    AlertDialog(onDismissRequest = onDismiss, title = { Text(title) },
        text = {
            Column(Modifier.selectableGroup()) {
                options.forEachIndexed { i, o ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).selectable(selected = i == picked, role = Role.RadioButton) { picked = i },
                        verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(i == picked, null)
                        Spacer(Modifier.width(12.dp))
                        Text(label(o))
                    }
                }
                note?.let { Text(it, Modifier.padding(top = 8.dp), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                extra?.invoke()
            }
        },
        confirmButton = { TextButton(onClick = { options.getOrNull(picked)?.let(onChoose); onDismiss() }) { Text("OK") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } })
}

/** Delete account confirmation: a standard dialog with a title, a red Log in to delete, and Cancel. */
@Composable
internal fun DeleteAccountDialog(onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(onDismissRequest = onDismiss, title = { Text("Delete account?") }, text = { Text(UiText.DELETE_CONFIRM) },
        confirmButton = {
            TextButton(onClick = onConfirm, colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error)) { Text("Log in to delete") }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Cancel") } })
}
