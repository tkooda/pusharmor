package com.pusharmor.app

import android.net.Uri
import com.pusharmor.app.notify.HistoryFilter
import com.pusharmor.app.notify.HistoryFilter.Chip
import com.pusharmor.app.notify.Notifier
import com.pusharmor.app.notify.Policy
import com.pusharmor.app.session.Session
import com.pusharmor.app.ui.AppViewModel
import com.pusharmor.app.ui.AuthLinkActivity
import com.pusharmor.app.ui.CodeInput
import com.pusharmor.app.ui.ShareActivity
import com.pusharmor.app.ui.UiText
import com.pusharmor.app.ui.pairingScrollTop
import com.pusharmor.app.ui.platformIcon
import com.pusharmor.app.ui.theme.PaIcons
import com.pusharmor.app.notify.AppEffects
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = android.app.Application::class)
class AppLogicTest {
    @Test fun bottomTabsInClientOrder() {
        // Same order as iOS and the extensions: Send, History, Devices, Settings.
        assertEquals(listOf("Send", "History", "Devices", "Settings"), com.pusharmor.app.ui.NAV_TABS.map { it.second })
        assertEquals(listOf("send", "history", "peers", "settings"), com.pusharmor.app.ui.NAV_TABS.map { it.first })
    }

    @Test fun iosPlatformLabel() {
        assertEquals("iOS", AppEffects.platformLabel("ios"))
    }

    @Test fun cliPlatformLabelAndIcon() {
        assertEquals("CLI", AppEffects.platformLabel("cli"))
        assertEquals(PaIcons.Terminal, platformIcon("cli"))
        assertEquals(PaIcons.Devices, platformIcon("other"))
    }

    @Test fun lockScreenWatchHidePolicy() {
        // effective = main AND peer
        assertFalse(Policy.of(true, true, true, true, false, false).privateOnLockScreen)
        assertTrue(Policy.of(false, true, true, true, false, false).privateOnLockScreen)
        assertTrue(Policy.of(true, false, true, true, false, false).privateOnLockScreen)
        assertTrue(Policy.of(true, true, true, false, false, false).localOnly)
        assertTrue(Policy.of(true, true, false, true, false, false).localOnly)
        // Always hide (main or peer) wins over lock screen and watch
        val h = Policy.of(false, false, true, true, false, true)
        assertTrue(h.hideAll); assertFalse(h.privateOnLockScreen)
        assertTrue(Policy.of(true, true, true, true, true, false).hideAll)
        // main off greys the per-peer switches
        assertFalse(Policy.peerSwitchEnabled(false))
        // content hidden in notifications greys the per-device lock screen switch too.
        assertFalse(Policy.peerLockEnabled(showContent = false, mainLock = true))
        assertFalse(Policy.peerLockEnabled(showContent = true, mainLock = false))
        assertTrue(Policy.peerLockEnabled(showContent = true, mainLock = true))
        // Per-device content off greys the per-device lock screen switch.
        assertFalse(Policy.peerLockEnabled(showContent = true, mainLock = true, peerShowContent = false))
    }

    @Test fun peersScrollTopOnlyWhenPairingGrows() {
        assertTrue(pairingScrollTop(0, 1, aiming = false))
        assertTrue(pairingScrollTop(1, 2, aiming = false))
        assertFalse(pairingScrollTop(2, 1, aiming = false)) // a card left: keep the place
        assertFalse(pairingScrollTop(1, 1, aiming = false))
        assertFalse(pairingScrollTop(0, 1, aiming = true)) // a highlight scroll is still due
    }

    /** A filter that matches nothing keeps its chip: it never drops to All by itself. */
    @Test fun historyFilterKeepsTheActiveChipWithNoRows() {
        val rows = listOf(HistoryFilter.Row("a", true), HistoryFilter.Row("b", true))
        // the active device has no rows left: its chip stays, with the others
        assertEquals(listOf(Chip.All, Chip.PeerChip("a", "A"), Chip.PeerChip("b", "B"), Chip.PeerChip("c", "C")),
            HistoryFilter.chips(rows, Chip.PeerChip("c", "C")) { it.uppercase() })
        // only one device left: the active chip still shows, so it can be turned off
        assertEquals(listOf(Chip.All, Chip.PeerChip("a", "A"), Chip.PeerChip("c", "C")),
            HistoryFilter.chips(rows.take(1), Chip.PeerChip("c", "C")) { it.uppercase() })
        assertEquals(listOf(Chip.All, Chip.PeerChip("a", "A")), HistoryFilter.chips(rows.take(1), Chip.PeerChip("a", "A")) { it.uppercase() })
        assertEquals(listOf(Chip.All, Chip.Unknown), HistoryFilter.chips(rows.take(1), Chip.Unknown) { it })
        // nothing shows for a filter that matches nothing
        val h = com.pusharmor.store.HistoryEntity(direction = "RECEIVED", peerId = "a", type = "text", content = "x", n = null,
            pairingId = null, at = 0, read = true, results = "", count = 1)
        for (c in listOf(Chip.PeerChip("c", "C"), Chip.Unknown)) for (dirs in listOf(emptyList(), listOf("SENT"), listOf("RECEIVED"))) {
            val v = com.pusharmor.app.ui.historyView(listOf(h), c, dirs) { it.uppercase() }
            assertEquals(c, v.eff)
            assertTrue(v.shown.isEmpty())
            assertTrue(v.chips.contains(c))
        }
        // a device chip picks up the device's current name
        assertEquals(Chip.PeerChip("a", "A"), com.pusharmor.app.ui.historyView(listOf(h), Chip.PeerChip("a", "old"), emptyList()) { it.uppercase() }.eff)
    }

    @Test fun historyFilterChips() {
        val one = listOf(HistoryFilter.Row("a", true), HistoryFilter.Row("a", false))
        assertEquals(listOf<Chip>(Chip.All), HistoryFilter.chips(one) { it }) // peer chips hidden with one peer
        val rows = listOf(HistoryFilter.Row("a", true), HistoryFilter.Row("b", true), HistoryFilter.Row("a", false), HistoryFilter.Row(null, true))
        val chips = HistoryFilter.chips(rows) { it.uppercase() }
        assertEquals(listOf(Chip.All, Chip.PeerChip("a", "A"), Chip.PeerChip("b", "B"), Chip.Unknown), chips)
        // a peer chip shows received rows only
        assertEquals(1, rows.count { HistoryFilter.matches(it, Chip.PeerChip("a", "A")) })
        assertEquals(1, rows.count { HistoryFilter.matches(it, Chip.Unknown) })
        // Unknown only with an Unknown row, or while it is the active chip
        assertFalse(HistoryFilter.chips(rows.dropLast(1)) { it }.contains(Chip.Unknown))
        assertTrue(HistoryFilter.chips(rows.dropLast(1), Chip.Unknown) { it }.contains(Chip.Unknown))
        // a sent row has no peer id and is not Unknown
        val sent = HistoryFilter.Row(null, false)
        assertFalse(HistoryFilter.chips(listOf(HistoryFilter.Row("a", true), sent)) { it }.contains(Chip.Unknown))
        assertFalse(HistoryFilter.matches(sent, Chip.Unknown))
    }

    @Test fun shareDirectTargetOnlyFromAllSet() {
        val all = listOf("a", "b")
        assertEquals("a", ShareActivity.directTarget("a", all)) // shortcut id in All: preselected, still waits for the Send tap
        assertNull(ShareActivity.directTarget("hidden", all)) // not in All: picker
        assertNull(ShareActivity.directTarget(null, all))
        assertEquals("a", ShareActivity.directTarget(null, listOf("a"))) // single All peer
        assertEquals("a", ShareActivity.directTarget("hidden", listOf("a")))
        assertNull(ShareActivity.directTarget("hidden", emptyList()))
    }

    @Test fun shareOnlyWhenSignedIn() {
        assertTrue(ShareActivity.canShare(registered = true, signedOut = false))
        assertFalse(ShareActivity.canShare(registered = true, signedOut = true)) // logged out keeps its keys and self row
        assertFalse(ShareActivity.canShare(registered = false, signedOut = false))
    }

    @Test fun shareIgnoresPeerExtra() {
        val i = android.content.Intent().putExtra("peer", "hidden")
        val id = i.getStringExtra(androidx.core.content.pm.ShortcutManagerCompat.EXTRA_SHORTCUT_ID)
        assertNull(ShareActivity.directTarget(id, listOf("a", "b")))
    }

    @Test fun codeEntry() {
        assertEquals("7KQM9X", CodeInput.clean("7kqm9x"))
        assertEquals("011011", CodeInput.clean("OIL0il"))
        assertEquals("7KQM9X", CodeInput.clean("7K-QM 9X!"))
        assertEquals("ABC", CodeInput.clean("abc"))
        assertEquals("7KQM9X", CodeInput.fromPaste("Your code: 7KQ-M9X."))
        assertEquals("7KQM9X", CodeInput.fromPaste("7KQ M9X"))
        assertNull(CodeInput.fromPaste("no code here at all"))
    }

    @Test fun appLinkTicketFromFragmentOrQuery() {
        assertEquals("t1" to "a@b.com", AuthLinkActivity.parse(Uri.parse("https://pusharmor.com/auth/android#ticket=t1&email=a%40b.com")))
        assertEquals("t2" to "c@d.com", AuthLinkActivity.parse(Uri.parse("https://pusharmor.com/auth/android?ticket=t2&email=c@d.com")))
        assertEquals(null to null, AuthLinkActivity.parse(Uri.parse("https://evil.example/auth/android?ticket=t")))
    }

    @Test fun channelIdsRandomPerInstallAndTagsDistinct() {
        assertNotEquals(Notifier.randomChannelId(), Notifier.randomChannelId())
        assertEquals(22, Notifier.randomChannelId().length)
        assertTrue(Notifier.pairId("qtqwAJuYP9_Yd8FBzzto5w") >= 0)
        assertEquals(3, setOf(Notifier.TAG_MSG, Notifier.TAG_NOTICE, Notifier.TAG_PAIR).size)
    }

    @Test fun spentIntentIsNotReplayed() {
        val hist = android.content.Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY
        assertTrue(com.pusharmor.app.ui.MainActivity.shouldHandle(false, 0))
        assertFalse(com.pusharmor.app.ui.MainActivity.shouldHandle(true, 0))
        assertFalse(com.pusharmor.app.ui.MainActivity.shouldHandle(false, hist))
        assertFalse(com.pusharmor.app.ui.MainActivity.shouldHandle(false, hist or android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
        assertTrue(com.pusharmor.app.ui.MainActivity.shouldHandle(false, android.content.Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    @Test fun ticketExtrasOnlyThroughTheAuthHop() {
        val ctx = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        // an exported entry: any app can start MainActivity with these extras
        val direct = android.content.Intent(ctx, com.pusharmor.app.ui.MainActivity::class.java).putExtra("ticket", "x").putExtra("email", "evil")
        assertNull(com.pusharmor.app.ui.MainActivity.authExtras(direct))
        val hop = AuthLinkActivity.forward(ctx, "t1", "a@b.com")
        assertEquals("t1" to "a@b.com", com.pusharmor.app.ui.MainActivity.authExtras(hop))
    }

    @Test fun routeAndPeerExtrasOnlyThroughTheOpenAlias() {
        val main = com.pusharmor.app.ui.MainActivity
        assertEquals("history", main.safeRoute("history"))
        assertNull(main.safeRoute("nope"))
        assertNull(main.safeRoute(null))
        val ctx = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        val direct = android.content.Intent(ctx, com.pusharmor.app.ui.MainActivity::class.java).putExtra("route", "send").putExtra("peer", "p")
        assertNull(main.ownExtras(direct))
        val own = main.openIntent(ctx, "send").putExtra("peer", "p")
        assertEquals("p" to "send", main.ownExtras(own))
        assertEquals("p" to null, main.ownExtras(main.openIntent(ctx, "bogus").putExtra("peer", "p")))
    }

    @Test fun historyRowExtraOnlyForHistoryThroughTheOpenAlias() {
        // A notification tap opens History at its row and flashes it.
        val main = com.pusharmor.app.ui.MainActivity
        val ctx = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        assertEquals(42L, main.flashExtra(main.openIntent(ctx, "history").putExtra("history", 42L)))
        assertNull(main.flashExtra(main.openIntent(ctx, "history")))
        assertNull(main.flashExtra(main.openIntent(ctx, "peers").putExtra("history", 42L)))
        assertNull(main.flashExtra(android.content.Intent(ctx, com.pusharmor.app.ui.MainActivity::class.java).putExtra("route", "history").putExtra("history", 42L)))
    }

    @Test fun pendingRouteChangeNotifiesCompose() {
        // A notification tap while the app is open must recompose the effect that navigates.
        var changed = false
        val h = androidx.compose.runtime.snapshots.Snapshot.registerApplyObserver { _, _ -> changed = true }
        try {
            com.pusharmor.app.ui.MainActivity.pendingRoute = "history"
            androidx.compose.runtime.snapshots.Snapshot.sendApplyNotifications()
            assertTrue(changed)
        } finally {
            h.dispose()
            com.pusharmor.app.ui.MainActivity.pendingRoute = null
        }
    }

    @Test fun unifiedPushMessageRunsInAnExpeditedJob() {
        // onMessage hands off to WorkManager, not a thread the process can lose once it returns.
        val m = com.pusharmor.app.work.Work.upPushRequest(null, "abc").workSpec
        assertTrue(m.expedited)
        assertEquals(com.pusharmor.app.work.UpPushWorker::class.java.name, m.workerClassName)
        assertEquals("abc", m.input.getString("m"))
        assertNull(m.input.getString("probe"))
        val p = com.pusharmor.app.work.Work.upPushRequest("code1", null).workSpec
        assertEquals("code1", p.input.getString("probe"))
        assertNull(p.input.getString("m"))
    }

    @Test fun unifiedPushPayloadIsAsciiAndFitsTheJobInput() {
        // A non-ASCII 4096-byte payload would cross the 10 KB Data limit as U+FFFD and crash onMessage.
        assertTrue(runCatching { com.pusharmor.app.work.Work.upPushRequest(null, "\uFFFD".repeat(4096)) }.isFailure)
        assertNull(com.pusharmor.app.push.UpService.text(ByteArray(4096) { 0xC3.toByte() }))
        assertNull(com.pusharmor.app.push.UpService.text("ab\u00e9".toByteArray()))
        assertNull(com.pusharmor.app.push.UpService.text(ByteArray(0)))
        assertNull(com.pusharmor.app.push.UpService.text(ByteArray(4097) { 'a'.code.toByte() }))
        val max = com.pusharmor.app.push.UpService.text(ByteArray(4096) { '~'.code.toByte() })!!
        assertEquals(max, com.pusharmor.app.work.Work.upPushRequest(null, max).workSpec.input.getString("m"))
    }

    @Test fun selfNeverShowsAsAPeer() {
        // peers can emit before self: the own device must not show as a peer for that frame (critic14 #8)
        val ps = listOf(com.pusharmor.protocol.Peer(id = "me", platform = "android", created = 1),
            com.pusharmor.protocol.Peer(id = "b", platform = "android", created = 2))
        assertEquals(emptyList<com.pusharmor.protocol.Peer>(), com.pusharmor.app.ui.others(ps, null))
        assertEquals(listOf("b"), com.pusharmor.app.ui.others(ps, "me").map { it.id })
    }

    @Test fun unifiedPushJobNeverFailsTheChain() {
        // APPEND_OR_REPLACE: one FAILED job would fail every push queued behind it (critic14 #4).
        val r = kotlinx.coroutines.runBlocking { com.pusharmor.app.work.Work.neverFail { throw IllegalStateException("onFail threw") } }
        assertEquals(androidx.work.ListenableWorker.Result.success(), r)
    }

    @Test fun keystoreEcdhFailureIsCryptoExceptionAndPushPostsOneNotice() {
        val e = runCatching { com.pusharmor.app.keys.KeystoreKeyOps.wrap<ByteArray> { throw java.security.ProviderException("keystore") } }.exceptionOrNull()
        assertTrue(e is com.pusharmor.crypto.CryptoException)
        var notices = 0
        com.pusharmor.app.push.PushDispatcher.guard({ notices++ }) { throw java.security.ProviderException("keystore") }
        assertEquals(1, notices)
        com.pusharmor.app.push.PushDispatcher.guard({ notices++ }) {}
        assertEquals(1, notices)
    }

    private fun source(path: String) = java.io.File("src/main/kotlin/com/pusharmor/app/$path").readText()

    @Test fun historyDayChoices() {
        assertTrue(source("ui/MainScreens.kt").contains("ChoiceDialog(\"Delete messages older than\", listOf(1, 7, 14, 30, 90, 180, 365), days,"))
    }

    @Test fun messagesAreSentences() {
        // no raw "No keys", no unended notice, no "a > b" path as the Apple relay hint.
        assertFalse(source("session/Session.kt").contains("This device is not logged in."))
        assertFalse(source("session/Session.kt").contains("\"Bad reply\""))
        assertTrue(source("ui/UiText.kt").contains("confirmed this device.\""))
        assertTrue(source("ui/UiText.kt").contains("logged out.\""))
        assertFalse(source("session/Session.kt").contains("\"No keys\""))
        assertTrue(source("notify/AppEffects.kt").contains("peersNotice(\"Device list changed.\""))
        assertTrue(source("ui/MainScreens.kt").contains("Text(UiText.APPLE_RELAY_HINT,"))
        assertFalse(com.pusharmor.app.ui.UiText.APPLE_RELAY_HINT.contains(">"))
        assertTrue(com.pusharmor.app.ui.UiText.APPLE_RELAY_HINT.endsWith("."))
    }

    @Test fun shareTooLongGreysSend() {
        // a message over the cap opens the Send screen as is: no cut-down offer, Send is greyed by the cap.
        val share = source("ui/ShareActivity.kt")
        assertFalse(share.contains("Send the first") || share.contains("truncateUtf8"))
        assertTrue(share.contains("SendScreen(vm, text,"))
        val main = source("ui/MainScreens.kt")
        assertTrue(main.contains("bytes <= SizeCap.MAX_CONTENT_BYTES)) && \"send\" !in running)"))
    }

    @Test fun refreshFailureSaysWhy() {
        // Refresh offline shows the connection text; a busy relay server shows its own text.
        assertEquals("Unable to refresh the device list.\nThe relay server could not be reached. Check your internet connection and try again.", Session.refreshError(com.pusharmor.protocol.engine.ApiResult.Network))
        assertEquals("Unable to refresh the device list.\nThe relay server could not be reached. Check your internet connection and try again.", Session.refreshError(null))
        assertEquals("Unable to refresh the device list.\nThe relay server is not working right now. Try again later.",
            Session.refreshError(com.pusharmor.protocol.engine.ApiResult.Http(503, null)))
        assertTrue(source("ui/AppViewModel.kt").contains("io(UiText.UNABLE_REFRESH) { try { g.session.refresh()?.let { message.value = it } }"))
    }

    @Test fun pairingCardFooterHasRoomBelow() {
        // the Cancel pairing footer keeps the same 12 dp below it as above it, in every pairing state.
        val main = source("ui/MainScreens.kt")
        val card = main.substring(main.indexOf("private fun PairingCard("), main.indexOf("internal fun FingerprintPlate("))
        assertTrue(card.contains(".padding(start = 16.dp, end = 16.dp, top = 20.dp, bottom = 12.dp)"))
        assertTrue(card.contains("Row(Modifier.fillMaxWidth().padding(top = 12.dp)"))
    }

    @Test fun accountButtonsMatchHistoryActions() {
        // Delete account left, Log out right, centred, in the History Copy and Share chip style.
        val main = source("ui/MainScreens.kt")
        val settings = main.substring(main.indexOf("fun SettingsScreen("))
        val del = settings.indexOf("RowAction(\"Delete account\", PaIcons.Delete, error = true)")
        val out = settings.indexOf("RowAction(\"Log out\", PaIcons.Logout")
        assertTrue(del in 0 until out)
        assertTrue(settings.substring(0, del).contains("horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally)"))
        assertTrue(main.contains("MessageAction(\"Copy\", PaIcons.ContentCopy)"))
    }

    @Test fun settingsEndsWithTheBuildVersion() {
        assertEquals("Version 1.2.3", com.pusharmor.app.ui.UiText.version("1.2.3"))
        val main = source("ui/MainScreens.kt")
        val settings = main.substring(main.indexOf("fun SettingsScreen("))
        assertTrue(settings.contains("Text(UiText.version(BuildConfig.VERSION_NAME)"))
        assertEquals("Copy version", com.pusharmor.app.ui.UiText.COPY_VERSION)
        assertTrue(settings.contains("UiText.copyResult(com.pusharmor.app.notify.ActionActivity.copy(context, BuildConfig.VERSION_NAME))"))
        assertTrue(settings.indexOf("UiText.version(") > settings.indexOf("RowAction(\"Log out\""))
    }

    @Test fun aWebAddressIsCalledAUrl() {
        assertEquals("No app can open this URL.", com.pusharmor.app.ui.NO_APP_LINK)
        assertTrue(source("ui/SignInScreens.kt").contains("\"Send URLs or text to your devices."))
        assertTrue(source("ui/MainScreens.kt").contains("Share a URL from any app"))
    }

    @Test fun settingsLabelsAndValuesOnTheRight() {
        val main = source("ui/MainScreens.kt")
        val settings = main.substring(main.indexOf("fun SettingsScreen("))
        assertTrue(settings.contains("SettingRow(\"System notification settings\", \"Choose whether PushArmor can notify you, and set its sound, vibration, and pop-up style.\""))
        assertTrue(settings.contains("SettingRow(\"System lock screen settings\", \"Choose what Android shows on your lock screen for all apps, including PushArmor messages.\""))
        assertTrue(settings.contains("SwitchRow(\"Tapping a URL notification opens the URL\""))
        assertTrue(settings.contains("sub = \"When off, tapping opens the message in PushArmor, so you can check the URL first.\""))
        assertTrue(settings.contains("SettingRow(\"Delete messages older than\", modifier = m, value = UiText.days(days))"))
        assertTrue(settings.contains("SettingRow(\"Theme\", modifier = m, value = themePref.label)"))
        assertTrue(settings.contains("SettingRow(\"Push method\", modifier = m, value = pushName(pushNow),"))
        assertTrue(settings.contains("valueColor = if (pushName(pushNow) == UiText.PUSH_NONE_AVAILABLE) cs.error else null)"))
        assertFalse(settings.contains("Keep messages for"))
    }

    @Test fun addedLinesUseTheSmallDimStyle() {
        // Devices cards, pairing cards, and the device-limit picker
        val main = source("ui/MainScreens.kt")
        assertEquals(2, Regex("UiText.addedLine\\(p.created\\)\\?.let \\{ AddedLine\\(it\\) \\}").findAll(main).count())
        assertTrue(main.contains("Text(text, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)"))
        assertTrue(source("ui/SignInScreens.kt").contains("UiText.addedLine(p.created)?.let { AddedLine(it) }"))
        assertEquals(3, Regex("addedLine\\(").findAll(main + source("ui/SignInScreens.kt")).count())
    }

    @Test fun chooseFileIsASecondaryTextButton() {
        assertEquals("Or choose a file...", com.pusharmor.app.files.FileUi.CHOOSE_FILE)
        // a stock text button, not the outlined call-to-action style; Send stays the one main button
        val button = source("ui/FileViews.kt").substringAfter("internal fun ChooseFileButton(").substringBefore("\n}")
        assertTrue(button, button.contains("TextButton(onClick = onClick"))
        assertFalse(button, button.contains("OutlinedButton"))
    }

    @Test fun transientMessagesUseTheOneSnackbar() {
        // one SnackbarHost for the signed-in screens, fed by vm.message, which it takes at once (so none
        // comes back on another screen later). Toasts only where the screen closes at once.
        val vm = source("ui/AppViewModel.kt")
        assertTrue(vm.contains("g.session.rename(name)?.let { message.value = it }"))
        val activity = source("ui/MainActivity.kt")
        // The signed-in screens, and the Update and keys screens, which show before them.
        assertEquals(3, Regex("SnackbarHost\\(").findAll(activity).count())
        assertTrue(activity.contains("vm.message.value = null; shown?.cancel()"))
        val main = source("ui/MainScreens.kt")
        // Only the share sheet, which has no app snackbar, keeps its own.
        assertEquals(listOf("if (shared == null) SnackbarHost("), Regex(".{0,20}SnackbarHost\\(").findAll(main).map { it.value.trim() }.toList())
        assertFalse(main.contains("vm.message.collectAsState()"))
        for (f in listOf("ui/MainScreens.kt", "ui/MainActivity.kt", "ui/SignInScreens.kt")) assertFalse(f, source(f).contains("Toast.makeText"))
    }

    @Test fun toastsAndSnackbarsEndWithoutPeriod() {
        // Every Toast and snackbar in the app takes its text through UiText.brief, which drops each line's final period.
        val calls = java.io.File("src/main/kotlin").walk().filter { it.extension == "kt" }.flatMap { f ->
            Regex("""showSnackbar\(|Toast\.makeText\(\w+, """).findAll(f.readText()).map { f.name to f.readText().substring(it.range.last + 1).take(15) }
        }.toList()
        assertTrue(calls.size >= 8)
        for ((f, arg) in calls) assertTrue("$f: $arg", arg.startsWith("UiText.brief("))
        assertEquals("Unable to send to \"A.\"\nIt is no longer on this account", UiText.brief(UiText.sendResultText("unknown", "A.")!!))
        assertEquals("Unable to save the message\nTry again", UiText.brief(com.pusharmor.net.ErrorText.text(UiText.UNABLE_SAVE_MESSAGE, com.pusharmor.net.ErrorText.TRY_AGAIN)))
        assertEquals("Message sent to \"Laptop...\"", UiText.brief("Message sent to \"Laptop...\""))
        assertEquals("Wait...", UiText.brief("Wait..."))
        // Every text constant that can reach one, and the built texts, end without a period once shown there.
        val consts = listOf(UiText::class.java, com.pusharmor.net.ErrorText::class.java, Class.forName("com.pusharmor.app.ui.LaunchKt"))
            .flatMap { c -> c.declaredFields.filter { it.type == String::class.java && java.lang.reflect.Modifier.isStatic(it.modifiers) }.map { it.isAccessible = true; it.get(null) as String } }
        val built = listOf("sent", "gone", "logged out", "not listening", "unapproved", "denied", "unknown", "failed:x", "")
            .mapNotNull { UiText.sendResultText(it, "A") } + com.pusharmor.protocol.engine.PairStart.entries.mapNotNull { UiText.pairRefused(it, "A") } +
            listOf(UiText.checkAgainText(true, null), UiText.checkAgainText(false, null), com.pusharmor.net.ErrorText.tooMany(30),
                UiText.noPushApp(true), UiText.pushRefused("h", "ntfy", false), "Saved.", UiText.saved("a.txt"), UiText.unableSave("a.txt"), UiText.unableCopy("a.png"), UiText.SETTINGS_RESET).filterNotNull()
        for (t in consts + built) for (line in UiText.brief(t).split('\n')) assertFalse(line, line.endsWith(".") && !line.endsWith(".."))
    }

    @Test fun shareNeverSendsOnItsOwn() {
        // The app icon hands the text to SendScreen, which sends on the Send tap alone; only a Direct Share shortcut sends at once.
        val share = source("ui/ShareActivity.kt")
        assertTrue(share.contains("SendScreen("))
        assertEquals(1, Regex("""\bvm\.sendDirect\(""").findAll(share).count())
        assertTrue(share.substringAfter("private fun sendDirect(").contains("vm.sendDirect("))
        assertTrue(share.contains("directShortcut(intent.getStringExtra(ShortcutManagerCompat.EXTRA_SHORTCUT_ID)"))
        val main = source("ui/MainScreens.kt")
        val sends = Regex("""vm\.sendFromScreen\(""").findAll(main).map { it.range.first }.toList()
        assertEquals(1, sends.size)
        val screen = main.indexOf("fun SendScreen(")
        val button = main.indexOf("GreenButton(onClick", screen)
        assertTrue(screen in 0 until button && sends[0] > button && sends[0] < main.indexOf("text = UiText.sendLabel", button))
    }

    @Test fun sendChipsSitAtTheBottomJustAboveSend() {
        // As on iOS, the free space goes under the field and its caption row, so the chips sit just above Send.
        val main = source("ui/MainScreens.kt")
        val screen = main.substring(main.indexOf("fun SendScreen("), main.indexOf("private fun TypeCaption("))
        val top = screen.indexOf("Column(if (scrolls) Modifier else Modifier.weight(1f, fill = !inDialog)) {")
        val field = screen.indexOf("OutlinedTextField(text")
        val chips = screen.indexOf("val chips = UiText.sortedByName")
        val send = screen.indexOf("GreenButton(onClick")
        assertTrue(top in 0 until field && field < chips && chips < send)
    }

    @Test fun lastSendSelectionNeverBlocksTheMainThread() {
        // The Send screen reads and saves its last selection on the main thread: only suspending DataStore calls.
        for (name in listOf("lastSendTo", "saveSendTo")) {
            val m = com.pusharmor.app.data.Settings::class.java.methods.single { it.name == name }
            assertEquals(kotlin.coroutines.Continuation::class.java, m.parameterTypes.last())
        }
        val settings = source("data/Settings.kt")
        val body = settings.substring(settings.indexOf("suspend fun lastSendTo"), settings.indexOf("fun flag("))
        assertFalse(body.contains("runBlocking"))
        val main = source("ui/MainScreens.kt")
        val screen = main.substring(main.indexOf("fun SendScreen("), main.indexOf("private fun TypeCaption("))
        assertFalse(screen.contains("LAST_SEND_TO") || screen.contains("runBlocking"))
        val ctx = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        val s = com.pusharmor.app.data.Settings(ctx, com.pusharmor.store.PaDatabase.open(ctx, name = null, multiInstance = false).dao())
        kotlinx.coroutines.runBlocking { s.saveSendTo(listOf("a", "b")) }
        assertEquals("a,b", kotlinx.coroutines.runBlocking { s.lastSendTo() })
    }

    @Test fun http426ShowsUpdateScreenUntilVersionChanges() {
        val ctx = androidx.test.core.app.ApplicationProvider.getApplicationContext<android.content.Context>()
        val s = com.pusharmor.app.data.Settings(ctx, com.pusharmor.store.PaDatabase.open(ctx, name = null, multiInstance = false).dao())
        assertFalse(s.updateRequired("0.0.19"))
        s.markUpdateRequired("0.0.19")
        assertTrue(s.updateRequired("0.0.19"))
        assertTrue(s.updateRequired("0.0.19")) // every launch of the same version
        assertFalse(s.updateRequired("0.0.20")) // a new version clears the mark
        assertNull(s.get(com.pusharmor.app.data.Settings.K.UPDATE_REQUIRED))
        // The app hook marks it; the main screen and the share sheet gate on it before anything else.
        assertTrue(source("PaApp.kt").contains("onUpdateRequired = { settings.markUpdateRequired(BuildConfig.VERSION_NAME) }"))
        val act = source("ui/MainActivity.kt")
        val app = act.substring(act.indexOf("internal fun App("))
        assertTrue(app.substring(0, app.indexOf("vm.start.collectAsState()")).contains("UPDATE_REQUIRED) == com.pusharmor.app.BuildConfig.VERSION_NAME) { UpdateScreen("))
        assertTrue(act.contains("\"Please update PushArmor\"") && act.contains("\"https://pusharmor.com/download\""))
        val share = source("ui/ShareActivity.kt")
        assertTrue(share.indexOf("updateRequired(") in 0 until share.indexOf("canShare("))
        assertTrue(source("ui/AppViewModel.kt").contains("g.settings.updateRequired(com.pusharmor.app.BuildConfig.VERSION_NAME)"))
    }

    @Test fun largeFontAndLandscapeLayout() {
        val act = source("ui/MainActivity.kt")
        assertTrue(act.contains("label = { NavLabel(l) }") && act.contains("Text(text, maxLines = 1, softWrap = false"))
        val main = source("ui/MainScreens.kt")
        val hist = main.substring(main.indexOf("fun HistoryScreen("))
        assertTrue(hist.substring(0, hist.indexOf("\"No messages yet\"")).contains("verticalScroll(rememberScrollState())"))
        assertTrue(main.contains("FlowRow(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 12.dp)"))
    }

    @Test fun historyTileTapDoesNotGoToDevices() {
        val main = source("ui/MainScreens.kt")
        val rowAt = main.indexOf("private fun HistoryRow(")
        val row = main.substring(rowAt, main.indexOf("\n}\n", rowAt))
        assertFalse(row.contains("onPeer"))
        // Only the tile (combinedClickable) and the device name copy its ID; nothing else reacts.
        assertEquals(Regex("[cC]lickable\\(").findAll(row).count() - 1, Regex("[cC]lickable\\(onClickLabel = UiText.COPY_DEVICE_ID,").findAll(row).count())
        assertFalse(source("ui/MainActivity.kt").contains("HistoryScreen(vm, onPair = pair, onSend = { tab(\"send\") }) {"))
    }

    @Test fun permissionAndBannersRecheckedOnResume() {
        val act = source("ui/MainActivity.kt")
        assertTrue(act.contains("LaunchedEffect(tick) { ok = granted() }"))
        val main = source("ui/MainScreens.kt")
        val banners = main.substring(main.indexOf("private fun Banners("), main.indexOf("private fun BannerRow("))
        assertTrue(banners.contains("val tick = resumeTick()"))
        assertTrue(banners.contains("remember(tick,"))
        assertTrue(banners.contains("LaunchedEffect(tick)")) // the hibernation status, read off the main thread
    }

    @Test fun backStaysInTheApp() {
        val sign = source("ui/SignInScreens.kt")
        assertTrue(sign.contains("BackHandler(onBack = onBack)")) // Email screen
        assertTrue(sign.contains("BackHandler { vm.cancelLimit() }")) // device limit
        assertTrue(source("ui/MainActivity.kt").contains("popUpTo(\"peers\") { saveState = true }"))
    }

    /** The code step offers a new code after the resend countdown, with the same title and labels as the browser add-ons. */
    @Test fun emailScreenOffersANewCode() {
        val sign = source("ui/SignInScreens.kt")
        assertTrue(sign.contains("UiText.sendLabel(\"Get a new code\", left)"))
        assertTrue(sign.contains("UiText.sendLabel(\"Email me a code\", left)"))
        assertTrue(sign.contains("if (stage == 2) \"Check your email\""))
        assertTrue(sign.contains("Text(UiText.CODE_SENT_NOTE"))
        assertTrue(sign.contains("can never be read by our relay server or anyone else."))
        // Get a new code sends to the same address and stays on the code step.
        assertTrue(sign.contains("vm.message.value = null; checkFailed = false; resendTry++; if (needsSecurityCheck(email)) resending = true else resendWith(\"\") }"))
        assertTrue(sign.contains("if (rt != null) requestToken = rt\n                            } finally {\n                                requesting = false\n                                resending = false"))
        // Greyed while the security check shows; a check that fails does not leave the button greyed, and a new tap starts a new check.
        assertTrue(sign.contains("enabled = left <= 0 && !requesting && (!resending || checkFailed)) {\n                        Text(UiText.sendLabel(\"Get a new code\", left))"))
        assertTrue(sign.contains("playStore = vm.g.push.hasPlayServices, onFail = { checkFailed = true }, onError = { error = it }) { token ->"))
        assertTrue(sign.contains("if (!supported || failed) {\n        LaunchedEffect(Unit) { onFail() }"))
        assertTrue(sign.contains("if (request.isForMainFrame) view.post { onError(UiText.SECURITY_CHECK_LOAD_FAILED); onFail() }"))
        assertTrue(sign.contains("if (resending) key(resendTry) {"))
        assertFalse(sign.contains("left <= 0 && !resending"))
        // The security check fallback line keeps the normal text color.
        assertTrue(sign.contains("Text(UiText.SECURITY_CHECK_FAILED)\n"))
    }

    @Test fun deleteAccountAsksFirstAndCanBeCancelled() {
        val main = source("ui/MainScreens.kt")
        assertTrue(main.contains("RowAction(\"Delete account\", PaIcons.Delete, error = true) { confirmDelete = true }"))
        assertTrue(main.contains("confirmDelete = false; onDeleteAccount()"))
        assertTrue(com.pusharmor.app.ui.UiText.DELETE_CONFIRM.contains("cannot be undone"))
        val act = source("ui/MainActivity.kt")
        assertTrue(act.contains("onCancel = if (deleting)"))
        assertTrue(source("ui/SignInScreens.kt").contains("BackHandler(onBack = it)"))
    }

    @Test fun loginStepAndSendDraftSurviveRotation() {
        val sign = source("ui/SignInScreens.kt")
        for (v in listOf("email", "stage", "requestToken", "code")) assertTrue(v, sign.contains("var $v by rememberSaveable"))
        val main = source("ui/MainScreens.kt")
        assertTrue(main.contains("var text by rememberSaveable"))
        assertTrue(main.contains("var asText by rememberSaveable"))
        val act = source("ui/MainActivity.kt")
        for (v in listOf("deleting", "email", "skipped")) assertTrue(v, act.contains("var $v by rememberSaveable"))
    }

    @Test fun tryAgainGreysForTenSecondsAfterATap() {
        val t = 1_000_000L
        assertTrue(AppViewModel.tryAgainEnabled(null, t))
        assertFalse(AppViewModel.tryAgainEnabled(t, t)) // right after the tap
        assertFalse(AppViewModel.tryAgainEnabled(t, t + AppViewModel.TRY_AGAIN_GREY_MS - 1))
        assertTrue(AppViewModel.tryAgainEnabled(t, t + AppViewModel.TRY_AGAIN_GREY_MS))
        val ui = source("ui/MainScreens.kt")
        assertTrue(ui.contains("enabled = AppViewModel.tryAgainEnabled(tapped, "))
    }

    @Test fun secondTapOfARunningActionDoesNotRun() {
        val running = kotlinx.coroutines.flow.MutableStateFlow<Set<String>>(emptySet())
        assertTrue(AppViewModel.claim(running, "send"))
        assertFalse(AppViewModel.claim(running, "send")) // double tap while the first send is on its way
        assertTrue(AppViewModel.claim(running, "pair:a"))
        running.value = running.value - "send"
        assertTrue(AppViewModel.claim(running, "send")) // the call ended: a new tap runs
        val vm = source("ui/AppViewModel.kt")
        for (k in listOf("\"logout\"", "\"evict\"", "\"verify\"", "\"pair:\$id\"", "\"deny:\$id\"", "\"approve:\$id\"", "\"remove:\$id\""))
            assertTrue(k, vm.contains("once($k, "))
    }

    @Test fun removedOrLoggedOutWhileOpenLeavesTheSignedInScreens() {
        assertTrue(AppViewModel.needsReboot(Session.Start.READY, selfPresent = false, signedOut = false)) // device removed
        assertTrue(AppViewModel.needsReboot(Session.Start.READY, selfPresent = true, signedOut = true)) // logged out
        assertFalse(AppViewModel.needsReboot(Session.Start.READY, selfPresent = true, signedOut = false))
        assertFalse(AppViewModel.needsReboot(Session.Start.SIGNED_OUT, selfPresent = true, signedOut = true))
        assertFalse(AppViewModel.needsReboot(Session.Start.SIGN_IN, selfPresent = false, signedOut = false))
        assertFalse(AppViewModel.needsReboot(null, selfPresent = false, signedOut = false))
    }
}
