package com.pusharmor.app.push

import android.content.Context
import androidx.datastore.preferences.core.Preferences
import com.pusharmor.app.Graph
import com.pusharmor.app.data.Settings
import com.pusharmor.app.ui.UiText
import com.pusharmor.app.work.Work
import com.pusharmor.app.BuildConfig
import com.pusharmor.crypto.B64url
import com.pusharmor.net.WorkerClient
import org.unifiedpush.android.connector.UnifiedPush

/** Push method per flavor (section 5). play: FCM + UnifiedPush; foss: UnifiedPush only. */
interface PushFlavor {
    /** foss holds the constant "no Play services". */
    val hasPlayServices: Boolean

    /** Play services need an update or are disabled: shows Google's dialog to fix it and returns true; else false (foss: always). */
    fun resolvePlayServices(activity: android.app.Activity): Boolean = false

    /** The flavor can serve this push type. */
    fun canServe(type: String): Boolean

    /** Start of the chosen method (token fetch or distributor registration). */
    fun start(g: Graph)

    fun switchToUnifiedPush(g: Graph)
    fun switchToGoogle(g: Graph)

    /** Wipe: deleteToken() on FCM or UnifiedPush.unregister(). */
    fun stop(g: Graph)

    fun distributorCheck(g: Graph) = UnifiedPushSupport.distributorCheck(g)

    companion object {
        fun create(context: Context): PushFlavor = FlavorPush.create(context)
    }
}

/** UnifiedPush through the connector 3.x library (both flavors). */
object UnifiedPushSupport {
    const val INSTANCE = "default"

    /** The installed UnifiedPush apps; a test replaces it. */
    internal var installed: (Context) -> List<String> = { UnifiedPush.getDistributors(it) }

    /** The UnifiedPush app in use; a test replaces it. */
    internal var saved: (Context) -> String? = { UnifiedPush.getSavedDistributor(it) }

    /** Registration with the saved UnifiedPush app; a test replaces it. */
    internal var registerSaved: (Context) -> Unit = { UnifiedPush.register(it, INSTANCE, null, BuildConfig.VAPID_PUBLIC_KEY.ifEmpty { null }) }

    /** [saveOnly] false (a distributor unregister): never save the only installed UnifiedPush app, so no silent re-subscribe. */
    fun register(g: Graph, saveOnly: Boolean = true) {
        val c = g.app
        UnifiedPush.tryUseCurrentOrDefaultDistributor(c) { ok ->
            // The library saves a single UnifiedPush app only for an Activity context: save it here, as a pick in Settings does.
            val only = if (ok || !saveOnly) null else distributors(c).singleOrNull()
            if (only != null) UnifiedPush.saveDistributor(c, only)
            if (ok || only != null) registerSaved(c)
            else if (active(g)) g.settings.set(Settings.K.BANNER, "no_distributor")
        }
    }

    fun distributors(context: Context): List<String> = installed(context)

    /** A registration that lasted this long is registered again at once when the UnifiedPush app drops it. */
    const val QUICK_DROP_MS = 10_000L

    /**
     * The UnifiedPush app dropped the registration at [now] that started at [startedAt] (null = not known): null =
     * register again at once (it lasted [QUICK_DROP_MS] or more, which also resets the schedule), else the wait in ms
     * after [drops] quick drops in a row: 10 s doubling to 1 hour.
     */
    fun reRegisterDelay(startedAt: Long?, drops: Int, now: Long): Long? =
        if (startedAt == null || now - startedAt >= QUICK_DROP_MS) null else minOf(Work.BACKOFF_START_MS shl minOf(drops, 20), Work.RETRY_MAX_MS)

    /** The UnifiedPush app dropped the registration at [now]: register again at once, or later when it lasted under 10 s. */
    fun dropped(g: Graph, now: Long) {
        clearEndpoint(g)
        // After a switch to Google the distributor confirms the unregister: do not register again.
        if (!active(g)) return
        val s = g.settings
        val drops = s.get(Settings.K.UP_DROPS) ?: 0
        val delay = reRegisterDelay(s.get(Settings.K.UP_REG_START), drops, now)
        if (delay == null) {
            s.set(Settings.K.UP_DROPS, null)
            reRegister(g, now)
        } else {
            s.set(Settings.K.UP_DROPS, drops + 1)
            Work.upRegister(g.app, delay)
        }
    }

    /** Registers again after a drop. Removed inside the UnifiedPush app: the only installed one is not saved again. */
    fun reRegister(g: Graph, now: Long) {
        g.settings.set(Settings.K.UP_REG_START, now)
        register(g, saveOnly = false)
    }

    /** UnifiedPush is the push method in use: chosen, or the default without Google Play services. */
    fun active(type: String?, playServices: Boolean): Boolean = type == "unifiedpush" || (type == null && !playServices)

    fun active(g: Graph): Boolean = active(g.settings.get(Settings.K.PUSH_TYPE), g.push.hasPlayServices)

    /** Checked live on each return to the app: UnifiedPush is in use and no UnifiedPush app is installed. */
    fun noPushApp(context: Context, type: String?, playServices: Boolean): Boolean =
        active(type, playServices) && distributors(context).isEmpty()

    /** UnifiedPush is in use, none is saved, and several UnifiedPush apps are installed: the user chooses one. */
    fun mustChoose(context: Context, type: String?, playServices: Boolean): Boolean =
        active(type, playServices) && saved(context) == null && distributors(context).size >= 2

    /** A UnifiedPush app installed since the last open: register with it, with no user step. */
    fun registerIfInstalled(g: Graph) {
        if (active(g) && g.settings.get(Settings.K.UP_ENDPOINT) == null && distributors(g.app).isNotEmpty()) register(g)
    }

    /** A stale "no UnifiedPush app" flag is dropped once Google is the push method. */
    fun clearNoDistributor(g: Graph) {
        if (g.settings.get(Settings.K.BANNER)?.startsWith("no_distributor") == true) g.settings.set(Settings.K.BANNER, null)
    }

    /** Push could not be set up for the method in use: line 2 of the cannot-receive card, else null. */
    fun setupError(context: Context, prefs: Preferences?, playServices: Boolean): String? {
        val code = prefs?.get(Settings.K.PUSH_SETUP) ?: return null
        val up = active(prefs[Settings.K.PUSH_TYPE], playServices)
        if (up == (code == "fcm_token")) return null
        return UiText.pushSetup(code, if (up) saved(context)?.let { appName(context, it) } else null)
    }

    /** Each push setup result as it happens (true = a token or address arrived), for a Check again that waits on its retry. */
    val setupResults = kotlinx.coroutines.flow.MutableSharedFlow<Boolean>(extraBufferCapacity = 8)

    /** Records a push setup failure ([Settings.K.PUSH_SETUP]); the cannot-receive card says it. */
    fun setupFailed(g: Graph, code: String) {
        if (g.settings.get(Settings.K.PUSH_SETUP) != code) g.settings.set(Settings.K.PUSH_SETUP, code)
        setupResults.tryEmit(false)
    }

    /** A token or address arrived: a setup failure no longer holds. */
    fun setupOk(g: Graph) {
        if (g.settings.get(Settings.K.PUSH_SETUP) != null) g.settings.set(Settings.K.PUSH_SETUP, null)
        setupResults.tryEmit(true)
    }

    /** The relay server refused the push address: its host and the UnifiedPush app's name, else null. */
    fun refused(context: Context, prefs: Preferences?, playServices: Boolean): Pair<String, String>? {
        if (prefs?.get(Settings.K.PUSH_REFUSED) != true || !active(prefs[Settings.K.PUSH_TYPE], playServices)) return null
        val host = prefs[Settings.K.UP_ENDPOINT]?.let { android.net.Uri.parse(it).host } ?: return null
        val pkg = saved(context) ?: return null
        return host to appName(context, pkg)
    }

    /** The app name of the UnifiedPush app [pkg], else the package name. */
    fun appName(context: Context, pkg: String): String {
        val pm = context.packageManager
        return try { pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString() } catch (e: Exception) { pkg }
    }

    /**
     * Makes [distributor] the UnifiedPush app: the one in use before is unregistered first, so it stops pushing.
     * Registers at once while UnifiedPush is the push method; else the caller switches to UnifiedPush, which registers.
     */
    fun pick(g: Graph, distributor: String) {
        val old = saved(g.app)
        if (old != null && old != distributor) try { UnifiedPush.unregister(g.app, INSTANCE) } catch (e: Exception) { }
        // The new app's address is then always stored and sent, even when it equals the old one.
        clearEndpoint(g)
        UnifiedPush.saveDistributor(g.app, distributor)
        if (active(g)) UnifiedPush.register(g.app, INSTANCE, null, BuildConfig.VAPID_PUBLIC_KEY.ifEmpty { null })
    }

    /** On app start and daily: saved distributor gone -> clear endpoint + banner; else register again (idempotent). */
    fun distributorCheck(g: Graph) {
        if (g.settings.get(Settings.K.PUSH_TYPE) != "unifiedpush") return
        val saved = UnifiedPush.getSavedDistributor(g.app)
        if (saved == null || saved !in distributors(g.app)) {
            clearEndpoint(g)
            g.settings.set(Settings.K.BANNER, "no_distributor")
        } else {
            UnifiedPush.register(g.app, INSTANCE, null, BuildConfig.VAPID_PUBLIC_KEY.ifEmpty { null })
        }
    }

    fun clearEndpoint(g: Graph) {
        g.settings.set(Settings.K.UP_ENDPOINT, null); g.settings.set(Settings.K.UP_P256DH, null); g.settings.set(Settings.K.UP_AUTH, null)
        g.settings.set(Settings.K.UP_VERIFIED, false)
        g.settings.set(Settings.K.PUSH_REFUSED, false)
    }

    /** Lenient decode of the library's base64 (padding or not), re-encoded as strict b64url. */
    fun strict(b64: String): String? {
        val t = b64.trimEnd('=').replace('+', '-').replace('/', '_')
        return B64url.decodeOrNull(t)?.let { B64url.encode(it) }
    }

    /** New endpoint: PATCH only when endpoint or keys differ from the stored ones. */
    fun onNewEndpoint(g: Graph, url: String, pubKey: String?, auth: String?) {
        val p = pubKey?.let { strict(it) } ?: return setupFailed(g, "up_keys")
        val a = auth?.let { strict(it) } ?: return setupFailed(g, "up_keys")
        setupOk(g)
        val s = g.settings
        s.set(Settings.K.UP_REG_START, System.currentTimeMillis())
        if (s.get(Settings.K.UP_ENDPOINT) == url && s.get(Settings.K.UP_P256DH) == p && s.get(Settings.K.UP_AUTH) == a) return
        s.set(Settings.K.UP_ENDPOINT, url); s.set(Settings.K.UP_P256DH, p); s.set(Settings.K.UP_AUTH, a)
        s.set(Settings.K.PUSH_TYPE, "unifiedpush")
        s.set(Settings.K.UP_VERIFIED, false)
        s.set(Settings.K.UP_REGISTERED_AT, System.currentTimeMillis())
        s.set(Settings.K.BANNER, null)
        Work.patchPush(g.app)
    }

    fun pushJson(g: Graph): Pair<String, List<String>>? {
        val s = g.settings
        val e = s.get(Settings.K.UP_ENDPOINT) ?: return null
        val p = s.get(Settings.K.UP_P256DH) ?: return null
        val a = s.get(Settings.K.UP_AUTH) ?: return null
        return WorkerClient.obj("type" to WorkerClient.str("unifiedpush"), "endpoint" to WorkerClient.str(e), "p256dh" to WorkerClient.str(p), "auth" to WorkerClient.str(a)) to
            listOf("unifiedpush", e, p, a)
    }
}
