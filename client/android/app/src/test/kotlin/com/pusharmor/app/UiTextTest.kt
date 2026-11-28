package com.pusharmor.app

import com.pusharmor.app.ui.UiText
import com.pusharmor.app.ui.UiText.Mark
import com.pusharmor.protocol.ContentType
import com.pusharmor.protocol.Peer
import com.pusharmor.protocol.engine.PairStart as P
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset

/** Screen text rules: status priority, counter, send label, send screen rules, fingerprint label, days, middle ellipsis. */
class UiTextTest {
    private val pinned = Peer(id = "p", platform = "chrome", signPub = "s", encPub = "e", pairingId = ByteArray(16),
        approved = true, approveVerified = true)

    @Test fun copyTexts() {
        // Every Android version confirms a copy, 13 and later too. A failure always shows.
        assertEquals("Copied", UiText.copyResult(true))
        assertEquals("Unable to copy\nSelect the text and copy it by hand", UiText.copyResult(false))
    }

    @Test fun fileSaveAndCopyTextsNameTheFile() {
        assertEquals("Saved \"a.pdf\"", UiText.saved("a.pdf"))
        assertEquals("Unable to save \"a.pdf\"\nTry again", UiText.brief(com.pusharmor.net.ErrorText.text(UiText.unableSave("a.pdf"), com.pusharmor.net.ErrorText.TRY_AGAIN)))
        assertEquals("Unable to copy \"a.png\"", UiText.unableCopy("a.png"))
        // a long name is cut in the middle to 24 characters, the start and the extension kept
        val long = "my-very-long-vacation-photo-2026.jpg"
        assertEquals("my-very-long-v...026.jpg", UiText.cutFile(long))
        assertEquals(24, UiText.cutFile(long).length)
        assertEquals("x".repeat(24), UiText.cutFile("x".repeat(24)))
        assertEquals("Saved \"my-very-long-v...026.jpg\"", UiText.saved(long))
        assertEquals("Unable to save \"my-very-long-v...026.jpg\"", UiText.unableSave(long))
        assertEquals("Unable to copy \"my-very-long-v...026.jpg\"", UiText.unableCopy(long))
        assertEquals("No app can open \"my-very-long-v...026.jpg\".", com.pusharmor.app.ui.noAppOpens(long))
        assertEquals("Unable to send.\nPushArmor closed before \"my-very-long-v...026.jpg\" was sent. Share it again",
            com.pusharmor.app.files.DirectSendService.closedText(long))
    }

    @Test fun shareSheetToastTexts() {
        assertEquals("Unable to send\nThis device is logged out. Open PushArmor and log in", UiText.brief(UiText.SHARE_LOGGED_OUT))
        assertEquals("Unable to send\nThere is no text or URL to send", UiText.brief(UiText.SHARE_NOTHING))
    }

    @Test fun keysBrokenTexts() {
        assertEquals("This device's keys have become unusable.", UiText.KEYS_BROKEN_TITLE)
        assertEquals("Tap Retry to try again. If this keeps happening, you can delete the broken keys. You will then log in again and pair all your devices again.", UiText.KEYS_BROKEN_BODY)
        assertEquals("Retry", UiText.KEYS_BROKEN_RETRY)
        assertEquals("Tap Retry to try again. If this keeps happening, you can reset this device. You will then log in again and pair all your devices again.", UiText.DATA_BROKEN_BODY)
        assertEquals("Delete broken keys", UiText.KEYS_BROKEN_DELETE)
        assertEquals("Delete broken keys?", UiText.KEYS_BROKEN_DIALOG_TITLE)
        assertEquals("This cannot be undone. You will need to pair all your devices again.", UiText.KEYS_BROKEN_DIALOG_BODY)
    }

    /** The push service line names only the host: lower case, a-z 0-9 . - only, at most 64, never the path or token. */
    @Test fun pushHostIsSanitised() {
        assertEquals("push.example.com", UiText.pushHost("https://Push.Example.com/abc?x=1"))
        val long = "a".repeat(96) + ".com"
        assertEquals("a".repeat(64), UiText.pushHost("https://$long/secret-token"))
        assertEquals("up.example.org", UiText.pushHost("https://up.example.org:8443/wpush/v2/tok3n#frag"))
        assertEquals(null, UiText.pushHost(null))
        assertEquals(null, UiText.pushHost("not a url"))
        val shown = com.pusharmor.net.ErrorText.of(UiText.UNABLE_SEND, com.pusharmor.protocol.engine.ApiResult.Http(400, "push endpoint not allowed"),
            UiText.pushHost("https://Push.Example.com/abc?x=1"))
        assertEquals("Unable to send.\nThis device's push service is not supported yet.\n(push.example.com)", shown)
        assertTrue(!shown.contains("abc") && !shown.contains("x=1"))
    }

    /** A message file that could not be written says why. */
    @Test fun saveFileReason() {
        assertEquals("PushArmor is not allowed to save there. Choose another location.", UiText.saveReason(SecurityException("denied")))
        assertEquals("Storage is full. Free some space and try again.", UiText.saveReason(java.io.IOException("write failed: ENOSPC (No space left on device)")))
        assertEquals("Try again.", UiText.saveReason(java.io.IOException("no stream")))
    }

    /** One picked device that did not get the message: what failed on line 1, why on line 2. */
    @Test fun sendResultForOneDevice() {
        val to = "Unable to send to \"Laptop\".\n"
        assertEquals(null, UiText.sendResultText("sent", "Laptop"))
        assertEquals("Unable to deliver message to \"Laptop\".\nOpen PushArmor on it to resolve.", UiText.sendResultText("gone", "Laptop"))
        assertEquals(to + "That device is logged out. Log in on that device to receive messages.", UiText.sendResultText("logged out", "Laptop"))
        assertEquals(to + "It has not listened recently. Run pusharmor listen on it.", UiText.sendResultText("not listening", "Laptop"))
        assertEquals(to + "It is not paired with this device. Pair with it to send it messages.", UiText.sendResultText("unapproved", "Laptop"))
        assertEquals(to + "It is not paired with this device.", UiText.sendResultText("denied", "Laptop"))
        assertEquals(to + "It is no longer on this account.", UiText.sendResultText("unknown", "Laptop"))
        assertEquals(to + "Its push service did not accept the message. Try again later.", UiText.sendResultText("failed:410", "Laptop"))
        val notReady = to + "It has not finished turning on notifications. Open PushArmor on it."
        assertEquals(notReady, UiText.sendResultText("failed", "Laptop"))
        assertEquals(notReady, UiText.sendResultText("", "Laptop"))
        assertEquals(notReady, UiText.sendResultText("some new word", "Laptop"))
    }

    @Test fun cannotReceiveTruthTable() {
        assertEquals(false, UiText.cannotReceive(true, false, false, false))
        assertEquals(true, UiText.cannotReceive(false, false, false, false))
        assertEquals(true, UiText.cannotReceive(true, true, false, false))
        assertEquals(true, UiText.cannotReceive(true, false, true, false))
        assertEquals(true, UiText.cannotReceive(true, false, false, true))
        assertEquals(true, UiText.cannotReceive(true, false, false, false, relayFault = true))
    }

    @Test fun cannotReceiveReasons() {
        assertEquals("Install ntfy or Sunup, or set Push method to Google.", UiText.noPushApp(google = true))
        assertEquals("Install ntfy or Sunup.", UiText.noPushApp(google = false))
        assertEquals("The relay server cannot send to \"push.example\". In ntfy, use its default server, or set Push method to Google.",
            UiText.pushRefused("push.example", "ntfy", google = true))
        assertEquals("The relay server cannot send to \"push.example\". In ntfy, use its default server.", UiText.pushRefused("push.example", "ntfy", google = false))
        assertEquals("Uses the free ntfy or Sunup app. Install one, keep its default server, then return to PushArmor.", UiText.UNIFIEDPUSH_NOTE)
    }

    @Test fun statusPriority() {
        assertEquals(Mark.OFF to "(missing)", UiText.status(pinned.copy(missing = true, loggedOut = true, reachable = false)))
        assertEquals(Mark.OFF to "Logged out", UiText.status(pinned.copy(loggedOut = true, reachable = false)))
        assertEquals(Mark.OFF to "Logged out", UiText.status(pinned.copy(loggedOut = true, listening = false)))
        assertEquals(Mark.OFF to "Not listening", UiText.status(pinned.copy(listening = false, reachable = false)))
        assertEquals(Mark.OFF to "Unreachable", UiText.status(pinned.copy(reachable = false)))
        assertEquals(Mark.OK to "Paired", UiText.status(pinned))
        assertEquals(Mark.WAIT to "Unconfirmed", UiText.status(pinned.copy(approveVerified = false)))
        // A device that logged in but is not paired here yet (Pair and Reject row).
        val fresh = pinned.copy(signPub = null, encPub = null, pairingId = null, approved = false, approveVerified = false)
        assertEquals(Mark.NOT_PAIRED to "Not paired", UiText.status(fresh))
        assertEquals(Mark.OFF to "Logged out", UiText.status(fresh.copy(loggedOut = true)))
    }

    @Test fun sendOnlyPeerIsNotInAllNorSelectable() {
        val ok = pinned.copy(id = "a", listApprovesMe = true, listAfterVerify = true)
        val cli = ok.copy(id = "c", platform = "cli", listening = false)
        assertTrue(ok.inAll)
        assertEquals(listOf("a"), com.pusharmor.protocol.allSet(listOf(ok, cli)).map { it.id })
        assertEquals(listOf("a"), UiText.sendable(listOf("c", "a"), listOf(ok, cli).filter { it.inAll }.map { it.id }))
    }

    @Test fun emailErrorClearsWhenValid() {
        val e = "Enter a valid email address."
        assertEquals(null, UiText.emailErrorAfterEdit(e, "a@b.com"))
        assertEquals(e, UiText.emailErrorAfterEdit(e, "a b@c"))
        assertEquals(e, UiText.emailErrorAfterEdit(e, "a@"))
        assertEquals(null, UiText.emailErrorAfterEdit(null, "a@"))
    }

    @Test fun codeFieldState() {
        assertEquals("Code, 0 of 6 entered", UiText.codeState(0))
        assertEquals("Code, 4 of 6 entered", UiText.codeState(4))
    }

    @Test fun pairRefusedSaysWhy() {
        // one message per reason; none mentions being online, since pairing is not live.
        assertEquals(null, UiText.pairRefused(P.STARTED, "Pixel"))
        assertEquals("This device is no longer on your account.", UiText.pairRefused(P.NO_DEVICE, ""))
        assertEquals("Already paired with \"Pixel\".", UiText.pairRefused(P.PAIRED, "Pixel"))
        assertEquals("Pairing with \"Pixel\" is already in progress.", UiText.pairRefused(P.IN_PROGRESS, "Pixel"))
        assertEquals("\"Pixel\" can't pair right now. Open PushArmor on that device, then try again.", UiText.pairRefused(P.NOT_READY, "Pixel"))
        for (r in P.entries) assertTrue(UiText.pairRefused(r, "Pixel")?.contains("online") != true)
    }

    @Test fun pairAgainNotice() {
        assertEquals("\"Chrome\" wants to pair again. Tap Pair on its row.", UiText.pairAgainNotice("Chrome"))
    }

    /** Device names are always in straight double quotes; no name reads "a device". */
    @Test fun deviceNoticesQuoteTheName() {
        assertEquals("\"Pixel\" confirmed this device.", UiText.approvedNotice("Pixel"))
        assertEquals("A device confirmed this device.", UiText.approvedNotice(null))
        assertEquals("\"Pixel\" renamed to \"Phone\"", UiText.renamedNotice("Pixel", "Phone"))
        assertEquals("A device renamed to \"Phone\"", UiText.renamedNotice(null, "Phone"))
        assertEquals("Rejected by \"Pixel\".", UiText.rejectedNotice("Pixel"))
        assertEquals("Rejected by a device.", UiText.rejectedNotice(null))
        assertEquals("\"Pixel\" logged out.", UiText.logoutNotice("Pixel", loggedOut = true))
        assertEquals("\"Pixel\" logged in.", UiText.logoutNotice("Pixel", loggedOut = false))
        assertEquals("A device logged out.", UiText.logoutNotice(null, loggedOut = true))
        assertEquals("\"Pixel\": Logged out", UiText.greyedChip("Pixel", "Logged out"))
        assertEquals("Messages from \"Pixel\" are blocked.", UiText.blockedChannel("Pixel"))
        assertEquals("Messages from a device are blocked.", UiText.blockedChannel(null))
        assertEquals("A device wants to pair again. Tap Pair on its row.", UiText.pairAgainNotice(null))
        assertEquals("Pairing with \"Pixel\" is in progress. Open PushArmor.", UiText.pairingInProgress("Pixel"))
        assertEquals("Pairing with a device is in progress. Open PushArmor.", UiText.pairingInProgress(null))
        assertEquals("\"Pixel\" wants to pair.", UiText.wantsToPairNotice("Pixel"))
        assertEquals("A new device wants to pair. Open PushArmor.", UiText.wantsToPairNotice(null))
        assertEquals("New device: compare K7QD", UiText.compareNotice("K7QD"))
        assertEquals("Unable to pair with \"Pixel\".\nThe old pairing was cancelled. Tap Pair to try again.", UiText.pairAgainFailed("Pixel"))
        assertEquals("Unable to read a message.\nIt is not valid or was damaged.", com.pusharmor.app.notify.Notifier.COULD_NOT_READ)
        assertEquals("We sent a 6-character code to this address. It can take a minute to arrive.", UiText.CODE_SENT_NOTE)
        assertEquals("New message from \"Pixel\"", UiText.newMessageFrom("Pixel"))
        assertEquals("New message from a device", UiText.newMessageFrom(null))
        assertEquals("Remove \"Pixel\" from this account? \"Pixel\" must log in again and pair with every device again.", UiText.removeDeviceBody("Pixel"))
        assertEquals("Delete \"Pixel\"?", UiText.deleteDeviceTitle("Pixel"))
        assertEquals("This removes \"Pixel\" from this device.", UiText.deleteDeviceBody("Pixel"))
        assertEquals("Rejected by \"Pixel\"", UiText.rejectedBy("Pixel"))
        assertEquals("Not paired on \"Pixel\"", UiText.notPairedOn("Pixel"))
        assertEquals("Waiting for \"Pixel\": open PushArmor there and tap Codes match.", UiText.waitingCodesMatch("Pixel"))
        assertEquals("Replied. Waiting for \"Pixel\".", UiText.repliedWaiting("Pixel"))
        assertEquals("Waiting for \"Pixel\" to reply.", UiText.waitingReply("Pixel"))
        assertEquals("No reply from \"Pixel\"\nCheck that notifications are on for PushArmor on both devices, then try again", UiText.noReplyFrom("Pixel"))
        assertEquals("\"Pixel\" still holds an earlier pairing. On \"Pixel\", tap Cancel pairing request, then tap Send again.", UiText.stillHolds("Pixel"))
    }

    @Test fun sendablePrunesDevicesThatCannotReceive() {
        // "b" turned logged out (left canReceive) and "x" is a preselect that never could receive.
        assertEquals(listOf("c", "a"), UiText.sendable(listOf("c", "b", "x", "a"), listOf("a", "c")))
        assertEquals(emptyList<String>(), UiText.sendable(listOf("b"), listOf("a")))
    }

    @Test fun rememberedSelection() {
        assertEquals(listOf("b", "c"), UiText.rememberedSelection("c,x,b", listOf("a", "b", "c")))
        assertEquals(emptyList<String>(), UiText.rememberedSelection(null, listOf("a")))
        assertEquals(emptyList<String>(), UiText.rememberedSelection("", listOf("a")))
        assertEquals(emptyList<String>(), UiText.rememberedSelection("x,y", listOf("a")))
    }

    @Test fun counterAndSendLabel() {
        assertEquals("(39 / 2000)", UiText.counter(39))
        assertEquals("(2000 / 2000)", UiText.counter(2000))
        assertEquals("Too long (2001 / 2000)", UiText.counter(2001))
        assertEquals("Send", UiText.sendLabel(0))
        assertEquals("Send to 1 device", UiText.sendLabel(1))
        assertEquals("Send to 2 devices", UiText.sendLabel(2))
        // Same text as iOS.
        assertEquals("Message sent to \"Laptop\"", UiText.sendToast(1, 1, 3, "Laptop"))
        assertEquals("Message sent to 1 device", UiText.sendToast(1, 1, 3))
        assertEquals("Sent to 0 of 1 device", UiText.sendToast(1, 0, 1))
        assertEquals("Sent to 1 of 3 devices", UiText.sendToast(2, 1, 3))
        assertEquals("Message sent to 2 devices", UiText.sendToast(2, 2, 2))
        assertEquals("Message sent to 2 devices", UiText.sendToast(2, 2, 5))
        assertEquals("Send to \"Laptop\"", UiText.sendLabel(1, "Laptop"))
        assertEquals("Send to 2 devices", UiText.sendLabel(2, "Laptop"))
        assertEquals("Send to \"Android device ad...\"", UiText.sendLabel(1, "Android device added 2026-10-29"))
        assertEquals("Send to \"12345678901234567890\"", UiText.sendLabel(1, "12345678901234567890"))
    }

    @Test fun sentTitleCountsTwoOrMoreRecipients() {
        val names = mapOf("a" to "Laptop", "b" to "Phone", "c" to "Tablet")
        assertEquals("Sent to 2 devices", UiText.sentTitle(mapOf("a" to "sent", "b" to "sent"), names::getValue))
        assertEquals("Sent to 3 devices", UiText.sentTitle(mapOf("a" to "sent", "b" to "sent", "c" to "sent"), names::getValue))
        assertEquals("Sent to 2 of 3 devices", UiText.sentTitle(mapOf("a" to "sent", "b" to "unreachable", "c" to "sent"), names::getValue))
        assertEquals("Sent to 1 of 2 devices", UiText.sentTitle(mapOf("a" to "failed:x", "b" to "sent"), names::getValue))
    }

    @Test fun sentTitleNamesTheOneRecipient() {
        val names = mapOf("a" to "Laptop", "b" to "Android device added 2026-10-29")
        assertEquals("Sent to \"Laptop\"", UiText.sentTitle(mapOf("a" to "sent"), names::getValue))
        assertEquals("Sent to \"Android device ad...\"", UiText.sentTitle(mapOf("b" to "sent"), names::getValue))
        assertEquals("Sent", UiText.sentTitle(mapOf("a" to "unreachable"), names::getValue))
        assertEquals("Sent", UiText.sentTitle(emptyMap(), names::getValue))
    }

    @Test fun sendScreenRules() {
        assertEquals("Send to (6 of 9)", UiText.sendToHeader(6, 9))
        assertEquals("Send to (0 of 1)", UiText.sendToHeader(0, 1))
        assertEquals(false, UiText.showAllChip(true, 1))
        assertEquals(true, UiText.showAllChip(true, 2))
        assertEquals(false, UiText.showAllChip(false, 5))
        assertEquals(false, UiText.showAllChip(true, 5, keyboardUp = true))
        assertEquals(true, UiText.chipVisible(selected = true, keyboardUp = true))
        assertEquals(false, UiText.chipVisible(selected = false, keyboardUp = true))
        assertEquals(true, UiText.chipVisible(selected = false, keyboardUp = false))
        assertEquals(true, UiText.chipVisible(selected = true, keyboardUp = false))
        // Keyboard up: the extra rows give way so the field keeps 2 lines (here 200 px); chips keep their space.
        assertEquals(true, UiText.sendExtrasShown(keyboardUp = true, areaPx = 500, chipsPx = 200, extrasPx = 100, fieldMinPx = 200))
        assertEquals(false, UiText.sendExtrasShown(keyboardUp = true, areaPx = 499, chipsPx = 200, extrasPx = 100, fieldMinPx = 200))
        assertEquals(false, UiText.sendExtrasShown(keyboardUp = true, areaPx = 300, chipsPx = 250, extrasPx = 100, fieldMinPx = 200))
        assertEquals(true, UiText.sendExtrasShown(keyboardUp = false, areaPx = 300, chipsPx = 250, extrasPx = 100, fieldMinPx = 200))
        assertEquals(false, UiText.showCounter(1799))
        assertEquals(true, UiText.showCounter(1800))
        assertEquals(true, UiText.showCounter(2049))
        assertEquals("Will be sent as URL", UiText.typeCaption(ContentType.URL))
        assertEquals("Will be sent as phone number", UiText.typeCaption(ContentType.TEL))
        assertEquals("Will be sent as text", UiText.typeCaption(ContentType.TEXT))
    }

    @Test fun screenReaderLabelsQuoteDeviceNames() {
        assertEquals("More options for \"Pixel 8\"", UiText.moreOptionsFor("Pixel 8"))
        assertEquals("\"Pixel 8\": Not paired yet", UiText.chipLabel("Pixel 8", "Not paired yet"))
        assertEquals(UiText.greyedChip("Pixel 8", "Not paired yet"), UiText.chipLabel("Pixel 8", "Not paired yet")) // the same text the tap shows
    }

    @Test fun newDeviceLabelIsNeverQuoted() {
        val x = UiText.peerLabel(null, "firefox")
        assertEquals("Unable to pair with New Firefox device.", UiText.unablePair(x))
        assertEquals("Unable to cancel pairing with New Firefox device.", UiText.unableCancelPairing(x))
        assertEquals("Unable to confirm New Firefox device.", UiText.unableConfirm(x))
        assertEquals("Unable to reject New Firefox device.", UiText.unableReject(x))
        assertEquals("Unable to remove New Firefox device.", UiText.unableRemove(x))
        assertEquals("Rejected by New Firefox device", UiText.rejectedBy(x))
        assertEquals("Waiting for New Firefox device to reply.", UiText.waitingReply(x))
        assertEquals("More options for New Firefox device", UiText.moreOptionsFor(x))
        assertEquals("New Firefox device: Not paired yet", UiText.chipLabel(x, "Not paired yet"))
        assertEquals("Send to New Firefox device", UiText.sendLabel(1, x))
        assertEquals("Sending to New Firefox device and \"Laptop\"", UiText.sendingTo(listOf(x, "Laptop")))
        assertEquals("Unable to pair with New Android device (907-331-064).", UiText.unablePair("New Android device (907-331-064)"))
        assertEquals("New Firefox device wants to pair.", UiText.wantsToPairNotice(x))
        // Real names keep their quotes.
        assertEquals("Unable to pair with \"Pixel 8\".", UiText.unablePair("Pixel 8"))
        assertEquals("Unable to pair with \"New Firefox devices\".", UiText.unablePair("New Firefox devices"))
    }

    @Test fun fingerprintIsReadPerCharacter() {
        assertEquals("Pairing code K, 7, Q, D", UiText.fingerprintLabel("K7QD"))
    }

    @Test fun addedDateIsYearMonthDayInTheGivenZone() {
        val utc = java.time.ZoneOffset.UTC
        assertEquals("1970-01-01", UiText.addedDate(0, utc))
        assertEquals("2026-11-23", UiText.addedDate(1_795_392_000L, utc))
        assertEquals("2026-11-23", UiText.addedDate(1_795_478_399L, utc))
        assertEquals("2026-11-24", UiText.addedDate(1_795_478_400L, utc))
        assertEquals("2026-11-22", UiText.addedDate(1_795_392_000L, java.time.ZoneOffset.ofHours(-5)))
    }

    @Test fun addedLineOnlyWhenTheDateIsKnown() {
        val utc = java.time.ZoneOffset.UTC
        assertEquals("Added: 2026-11-23", UiText.addedLine(1_795_392_000L, utc))
        assertEquals(null, UiText.addedLine(0, utc))
    }

    @Test fun dayLabels() {
        val utc = ZoneOffset.UTC
        val now = 1_760_000_000_000L
        assertEquals("Today", UiText.dayLabel(now - 60_000, now, utc))
        assertEquals("Yesterday", UiText.dayLabel(now - 86_400_000, now, utc))
        assertTrue(UiText.dayLabel(now - 3 * 86_400_000L, now, utc) !in setOf("Today", "Yesterday"))
        assertEquals("1 day", UiText.days(1))
        assertEquals("30 days", UiText.days(30))
    }

    @Test fun pairsTexts() {
        assertEquals("Not paired", UiText.pairsText(0))
        assertEquals("Paired with 1 device", UiText.pairsText(1))
        assertEquals("Paired with 2 devices", UiText.pairsText(2))
        assertEquals("Paired with 12 devices", UiText.pairsText(12))
    }

    @Test fun limitOrderFewestPairingsThenOldest() {
        fun p(id: String, approves: Int, approvedBy: Int, created: Long) = com.pusharmor.protocol.engine.ListedPeer(
            id = id, signPub = "", encPub = "", platform = "android", created = created, loggedOut = false, approves = approves,
            approvedBy = approvedBy, approvesMe = false, deniesMe = false, reachable = true, nameForMe = null)
        val sorted = UiText.limitOrder(listOf(p("a", 2, 1, 100), p("b", 0, 1, 300), p("c", 1, 0, 200), p("d", 0, 0, 400), p("e", 3, 0, 50)))
        assertEquals(listOf("d", "c", "b", "e", "a"), sorted.map { it.id })
    }

    @Test fun limitOrderByPairsWithFallback() {
        fun p(id: String, pairs: Int?, approves: Int, created: Long) = com.pusharmor.protocol.engine.ListedPeer(
            id = id, signPub = "", encPub = "", platform = "android", created = created, loggedOut = false, approves = approves,
            approvedBy = 0, approvesMe = false, deniesMe = false, reachable = true, nameForMe = null, pairs = pairs)
        val withPairs = UiText.limitOrder(listOf(p("a", 2, 0, 100), p("b", 0, 5, 300), p("c", 0, 0, 200), p("d", 1, 9, 50)))
        assertEquals(listOf("c", "b", "d", "a"), withPairs.map { it.id })
        val old = UiText.limitOrder(listOf(p("a", null, 2, 100), p("b", null, 0, 300), p("c", null, 0, 200)))
        assertEquals(listOf("c", "b", "a"), old.map { it.id })
        assertEquals("Paired with 2 devices\nLogged out.", UiText.limitRow(7, 7, true, true, 2))
        assertEquals("Trusts 1 device. Trusted by 0.", UiText.limitRow(1, 0, true, false, null))
    }

    @Test fun newDeviceTexts() {
        assertEquals("New Firefox device", UiText.peerLabel(null, "firefox"))
        assertEquals("New CLI device", UiText.peerLabel(null, "cli"))
        assertEquals("Pixel 8", UiText.peerLabel("Pixel 8", "android"))
        assertEquals("Pair with new Firefox device", UiText.pairWithNew("firefox"))
        assertEquals("Awaiting Firefox device's response", UiText.awaitingResponse("firefox"))
        assertEquals("Confirm the other device shows this code.", UiText.CONFIRM_CODE)
        assertEquals("A new device wants to pair", UiText.NEW_DEVICE_WANTS_TO_PAIR)
        assertEquals("Firefox device with ID 130-772-845", UiText.newDeviceWithId("firefox", "130-772-845"))
    }

    @Test fun sameShownNamesGetTheirIds() {
        val a = com.pusharmor.protocol.Peer(id = "a".repeat(40), platform = "android", name = "Pixel 8")
        val b = com.pusharmor.protocol.Peer(id = "b".repeat(40), platform = "android", name = "pixel 8")
        val c = com.pusharmor.protocol.Peer(id = "c".repeat(40), platform = "chrome", name = "Laptop")
        val all = listOf(a, b, c)
        assertEquals("Pixel 8 (${UiText.shortDeviceId(a.id)})", UiText.distinctLabel(a, all))
        assertEquals("pixel 8 (${UiText.shortDeviceId(b.id)})", UiText.distinctLabel(b, all))
        assertEquals("Laptop", UiText.distinctLabel(c, all))
        // Rename: only an exact match of the cleaned name is taken.
        assertEquals("Name already used by \"Pixel 8\" (${UiText.shortDeviceId(a.id)})\nRemove that device, or rename it on that device",
            UiText.nameTaken("  Pixel   8 ", all))
        assertEquals(null, UiText.nameTaken("PIXEL 8", listOf(a)))
    }

    @Test fun limitRowText() {
        assertEquals("Trusts 0 devices. Trusted by 0.", UiText.limitRow(0, 0, reachable = true, loggedOut = false))
        assertEquals("Trusts 1 device. Trusted by 1.", UiText.limitRow(1, 1, reachable = true, loggedOut = false))
        assertEquals("Trusts 2 devices. Trusted by 2.", UiText.limitRow(2, 2, reachable = true, loggedOut = false))
        assertEquals("Trusts 2 devices. Trusted by 1.\nUnreachable. Logged out.", UiText.limitRow(2, 1, reachable = false, loggedOut = true))
    }

    @Test fun renameFieldError() {
        assertEquals(null, UiText.nameError("Phone"))
        assertEquals(null, UiText.nameError("x".repeat(32)))
        assertEquals("Name too short", UiText.nameError(""))
        assertEquals("Invalid characters", UiText.nameError("Caf\u00e9"))
        assertEquals("Name too long\nUse 32 characters or fewer", UiText.nameError("x".repeat(33)))
        assertEquals("Name too long\nUse 32 characters or fewer", UiText.nameError("  " + "x".repeat(31) + " !" + "  "))
        assertEquals(null, UiText.nameError("  " + "x".repeat(32) + "  "))
        assertEquals("Invalid characters", UiText.nameError("My \"phone\""))
        assertEquals("Invalid characters", UiText.nameError("-phone"))
        // Shown names: disallowed characters read as ?, with no padding.
        assertEquals("Tom?s", UiText.peerLabel("Tom\u2019s", "android"))
        assertEquals("\"a?b\" confirmed this device.", UiText.approvedNotice("a{b"))
        assertEquals("Unable to pair with Firefox device\nIts name could not be read. Try pairing again", UiText.nameUnreadable("firefox"))
    }

    @Test fun middleEllipsisKeepsStartAndEnd() {
        val url = "https://www.example.com/recipes/weeknight-lemon-pasta"
        assertEquals(url, UiText.middleEllipsis(url) { it.length <= 80 })
        val cut = UiText.middleEllipsis(url) { it.length <= 27 }
        assertEquals(27, cut.length)
        assertEquals(1, Regex("\\.\\.\\.").findAll(cut).count()) // one "..." only
        assertTrue(cut.startsWith("https://www.exa"))
        assertTrue(cut.endsWith("pasta"))
        assertEquals("...", UiText.middleEllipsis(url) { it.length <= 3 })
    }

    @Test fun sendWithNoPairedDeviceShowsPairingGuidance() {
        assertTrue(UiText.noDevicesShown(selfLoaded = true, paired = 0))
        assertEquals(false, UiText.noDevicesShown(selfLoaded = true, paired = 1))
        assertEquals(false, UiText.noDevicesShown(selfLoaded = false, paired = 0)) // no flash before the store loads
        val copy = UiText.NO_DEVICES_TITLE + " " + UiText.NO_DEVICES_BODY
        assertTrue(copy.contains("Install PushArmor") && copy.contains("same account") && copy.contains("Tap Pair"))
        assertEquals(false, copy.contains("peer", ignoreCase = true))
    }

    @Test fun emailFieldRedWhileNonEmptyAndInvalid() {
        assertEquals(false, UiText.emailFieldError(""))
        for (bad in listOf("a", "a@", "@b.com", "a@@b.com", "a b@c.com", "a@b,com", "j\u00f6@b.com", "<a@b.com>")) assertTrue(bad, UiText.emailFieldError(bad))
        for (ok in listOf("a@b.com", " a@b.com ", "A.B+tag@Example.COM", "x@privaterelay.appleid.com")) assertEquals(ok, false, UiText.emailFieldError(ok))
        assertEquals(false, UiText.emailValid("a".repeat(250) + "@b.com"))
    }

    @Test fun noPairedDeviceZeroWaitingAndAfterPairing() {
        // Devices shows the first-pair steps while this holds; the tabs always show.
        assertTrue(UiText.noPairedDevice(emptyList())) // zero devices
        val waiting = pinned.copy(id = "w", signPub = null, encPub = null, pairingId = null, approved = false, approveVerified = false)
        assertTrue(UiText.noPairedDevice(listOf(waiting))) // a device waiting to pair
        assertEquals(false, UiText.noPairedDevice(listOf(waiting, pinned))) // first pairing done
        assertTrue(UiText.noPairedDevice(listOf(pinned.copy(removed = true)))) // every paired device removed
        val copy = UiText.FIRST_DEVICE_TITLE + UiText.FIRST_DEVICE_STEPS.joinToString() + UiText.FIRST_DEVICE_WAITING
        assertEquals(false, copy.contains("peer", ignoreCase = true))
    }

    @Test fun emptyHistoryLeadsToPairingOrSend() {
        // no paired device leads to pairing, paired devices lead to Send, nothing before this device loads.
        assertEquals(UiText.EmptyCta.PAIR, UiText.historyCta(selfLoaded = true, paired = 0))
        assertEquals(UiText.EmptyCta.SEND, UiText.historyCta(selfLoaded = true, paired = 2))
        assertEquals(null, UiText.historyCta(selfLoaded = false, paired = 0))
        assertEquals("Pair your first device to start sending.", UiText.PAIR_FIRST_CTA)
    }

    @Test fun renameInPlaceStartsCancelsSavesAndValidates() {
        val e = com.pusharmor.app.ui.NameEdit()
        e.start("Phone")
        // Editing starts with the whole name selected.
        assertTrue(e.editing)
        assertEquals(androidx.compose.ui.text.TextRange(0, 5), e.typed.selection)
        // Empty or too long: an error, and Save keeps editing and returns nothing.
        for (bad in listOf("", "x".repeat(33))) {
            e.typed = androidx.compose.ui.text.input.TextFieldValue(bad)
            assertTrue(e.error != null)
            assertEquals(null, e.save())
            assertTrue(e.editing)
        }
        e.cancel()
        assertEquals(false, e.editing)
        e.start("Phone"); e.typed = androidx.compose.ui.text.input.TextFieldValue("Kitchen")
        assertEquals(null, e.error)
        assertEquals("Kitchen", e.save())
        assertEquals(false, e.editing)
        // Enter and a Save tap in one frame: the second save submits nothing.
        assertEquals(null, e.save())
    }

    @Test fun hibernationBannerSaysWhyItMatters() {
        assertTrue(UiText.hibernationBanner(35).contains("receive messages"))
        assertTrue(UiText.hibernationBanner(35).contains("\"Manage app if unused\""))
        assertTrue(UiText.hibernationBanner(34).contains("\"Pause app activity if unused\""))
        assertTrue(UiText.hibernationBanner(33).contains("\"Pause app activity if unused\""))
        assertTrue(UiText.hibernationBanner(32).contains("\"Remove permissions and free up space\""))
        assertTrue(UiText.hibernationBanner(31).all { it.code < 128 })
    }

    @Test fun pairHowToStepsAreNumbered() {
        assertEquals(listOf("1. a", "2. b"), UiText.numbered(listOf("a", "b")))
        assertEquals(3, UiText.numbered(UiText.PAIR_HOWTO_STEPS).size)
    }

    @Test fun sendChipsSortByShownNameIgnoringCase() {
        val names = listOf("pixel", "Zed", "alpha", "Beta", "\u00c9clair", "Eagle")
        assertEquals(listOf("alpha", "Beta", "Eagle", "\u00c9clair", "pixel", "Zed"), UiText.sortedByName(names, { it }, java.util.Locale.US))
        assertEquals(listOf("a", "B", "c"), UiText.sortedByName(listOf("c", "B", "a"), { it }))
    }

    @Test fun sendWaitsOutCountdownOnlyForTheAddressJustSentTo() {
        val until = 1_000_000L + UiText.RESEND_MS
        assertEquals(42_000L, UiText.sendLeftMs(until, "sam@example.com", " Sam@Example.com ", 1_018_000L))
        assertEquals(0L, UiText.sendLeftMs(until, "sam@example.com", "sam@example.com", until))
        assertEquals(0L, UiText.sendLeftMs(until, "sam@example.com", "other@example.com", 1_018_000L))
        assertEquals(0L, UiText.sendLeftMs(0L, "", "sam@example.com", 1_018_000L))
    }

    @Test fun sendLabelCountsDownInWords() {
        assertEquals("Next", UiText.sendLabel("Next", 0))
        assertEquals("Next in 1 second", UiText.sendLabel("Next", 500))
        assertEquals("Next in 60 seconds", UiText.sendLabel("Next", 60_000))
        assertEquals("Next in 2 minutes", UiText.sendLabel("Next", 61_000))
    }

    @Test fun pairCommandLineHasTheCliShortIdAndNeverBreaks() {
        val raw = ByteArray(30) { it.toByte() }
        raw[9] = 0x38; raw[10] = 0x58; raw[11] = 0x05
        val id = java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(raw)
        assertEquals("994-894-349", UiText.shortDeviceId(id))
        val t = UiText.pairCommandLine("Server", id)
        assertEquals("To pair, run this on \"Server\": pusharmor\u00A0pair\u00A0994-894-349", t.text)
        assertTrue(t.spanStyles.any { it.item.fontFamily == androidx.compose.ui.text.font.FontFamily.Monospace })
    }

    @Test fun stepCaptions() {
        assertEquals("Deleting on your other devices (2 of 3)", UiText.deletingOnOthers(2, 3))
        assertEquals("Trying again (attempt 2 of 3)", UiText.tryingAgain(2))
        assertEquals("Removing \"Android, added Nov 3\"", UiText.removing(listOf("Android, added Nov 3")))
        assertEquals("Encrypting for \"Phone\"", UiText.encryptingFor("Phone"))
        assertEquals("Sending to \"Phone\"", UiText.sendingTo("Phone"))
    }

    @Test fun syncDeleteMissed() {
        assertEquals(null, UiText.syncDeleteMissed(emptyList()))
        assertEquals("Unable to delete on \"Phone\"\nThat device is logged out. Log in on that device to receive messages.", UiText.syncDeleteMissed(listOf("Phone" to "logged out")))
        assertEquals("Unable to delete on \"Phone\"\nIts push service did not accept the message. Try again later.", UiText.syncDeleteMissed(listOf("Phone" to "failed:fcm-500")))
        assertEquals("Unable to delete on \"Phone\" and \"Tab\"", UiText.syncDeleteMissed(listOf("Phone" to "gone", "Tab" to "logged out")))
        assertEquals("Unable to delete on \"A\", \"B\", and \"C\"", UiText.syncDeleteMissed(listOf("A" to "gone", "B" to "gone", "C" to "gone")))
    }
}
