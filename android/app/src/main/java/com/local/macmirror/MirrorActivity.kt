package com.local.macmirror

import android.app.AlertDialog
import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import org.json.JSONObject

class MirrorActivity : AppCompatActivity(), MacMirrorClient.Listener {

    companion object {
        const val EXTRA_HOST = "extra_host"
        const val EXTRA_PORT = "extra_port"
        const val EXTRA_PIN = "extra_pin"
    }

    private lateinit var mirrorSurface: MirrorSurfaceView
    private lateinit var hiddenKeyboardInput: EditText
    private lateinit var statusPill: LinearLayout
    private lateinit var statusDot: View
    private lateinit var statusLabel: TextView
    private lateinit var toolbarScroll: HorizontalScrollView
    private lateinit var toolbarRow: LinearLayout
    private lateinit var shortcutDockScroll: HorizontalScrollView
    private lateinit var shortcutDockRow: LinearLayout

    private lateinit var directBtn: TextView
    private lateinit var trackpadBtn: TextView
    private lateinit var keyboardBtn: TextView
    private lateinit var shortcutsBtn: TextView
    private lateinit var zoomBtn: TextView

    private val mainHandler = Handler(Looper.getMainLooper())
    private val latchedMods = linkedSetOf<String>()
    private val modButtons = mutableMapOf<String, TextView>()

    private var host: String = ""
    private var port: Int = 8420
    private var currentPin: String = ""
    private var client: MacMirrorClient? = null
    private var pinDialog: AlertDialog? = null
    private var isDestroyedFlag = false
    private var keyboardOpen = false
    private var shortcutsOpen = false
    private var ignoreNextTextChange = false
    private var wifiLock: WifiManager.WifiLock? = null
    private val reconnectRunnable = Runnable {
        if (!isDestroyedFlag && !isFinishing) {
            connectClient()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContentView(R.layout.activity_mirror)
        enableImmersiveMode()

        host = intent.getStringExtra(EXTRA_HOST) ?: ""
        port = intent.getIntExtra(EXTRA_PORT, 8420)
        currentPin = intent.getStringExtra(EXTRA_PIN) ?: ""

        if (host.isBlank()) {
            finish()
            return
        }

        mirrorSurface = findViewById(R.id.mirrorSurface)
        hiddenKeyboardInput = findViewById(R.id.hiddenKeyboardInput)
        statusPill = findViewById(R.id.statusPill)
        statusDot = findViewById(R.id.statusDot)
        statusLabel = findViewById(R.id.statusLabel)
        toolbarScroll = findViewById(R.id.toolbarScroll)
        toolbarRow = findViewById(R.id.toolbarRow)
        shortcutDockScroll = findViewById(R.id.shortcutDockScroll)
        shortcutDockRow = findViewById(R.id.shortcutDockRow)

        mirrorSurface.controlListener = object : MirrorSurfaceView.ControlListener {
            override fun onControlEvent(json: JSONObject) {
                client?.sendControl(json)
            }

            override fun onStageTouched() {
                if (toolbarScroll.visibility == View.VISIBLE) {
                    toolbarScroll.visibility = View.GONE
                }
            }
        }

        statusPill.setOnClickListener {
            toolbarScroll.visibility = if (toolbarScroll.visibility == View.VISIBLE) View.GONE else View.VISIBLE
        }

        buildToolbar()
        buildShortcutDock()
        setupKeyboardBridge()
        acquireWifiLock()
        connectClient()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) enableImmersiveMode()
    }

    override fun onDestroy() {
        isDestroyedFlag = true
        mainHandler.removeCallbacks(reconnectRunnable)
        pinDialog?.dismiss()
        client?.stop()
        releaseWifiLock()
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun acquireWifiLock() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wm.createWifiLock(mode, "MacMirror:Stream").apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {
        }
    }

    private fun releaseWifiLock() {
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Exception) {
        }
        wifiLock = null
    }

    private fun enableImmersiveMode() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }

    private fun connectClient() {
        mainHandler.removeCallbacks(reconnectRunnable)
        client?.stop()
        val c = MacMirrorClient(host, port, currentPin, this)
        client = c
        c.start()
    }

    // MARK: - HUD Toolbar & Mac Shortcut Dock

    private fun buildToolbar() {
        directBtn = makeHudChip("👆 Direct Touch", active = true) {
            mirrorSurface.touchMode = MirrorSurfaceView.TouchMode.DIRECT
            styleChip(directBtn, true)
            styleChip(trackpadBtn, false)
            toolbarScroll.visibility = View.GONE
        }
        trackpadBtn = makeHudChip("🖱 Trackpad", active = false) {
            mirrorSurface.touchMode = MirrorSurfaceView.TouchMode.TRACKPAD
            styleChip(trackpadBtn, true)
            styleChip(directBtn, false)
            toolbarScroll.visibility = View.GONE
        }
        keyboardBtn = makeHudChip("⌨️ Keyboard", active = false) {
            toggleSoftKeyboard()
        }
        shortcutsBtn = makeHudChip("⌘ Mac Keys", active = false) {
            shortcutsOpen = !shortcutsOpen
            shortcutDockScroll.visibility = if (shortcutsOpen) View.VISIBLE else View.GONE
            styleChip(shortcutsBtn, shortcutsOpen)
        }
        zoomBtn = makeHudChip("🔍 1.0×", active = false) {
            val z = mirrorSurface.cycleZoom()
            zoomBtn.text = String.format("🔍 %.1f×", z)
            styleChip(zoomBtn, z > 1.05f)
        }
        val reconnectBtn = makeHudChip("↻ Reconnect", active = false) {
            toolbarScroll.visibility = View.GONE
            connectClient()
        }
        val disconnectBtn = makeHudChip("✕ Exit", active = false) {
            finish()
        }

        listOf(directBtn, trackpadBtn, keyboardBtn, shortcutsBtn, zoomBtn, reconnectBtn, disconnectBtn).forEach {
            toolbarRow.addView(it)
        }
    }

    private fun buildShortcutDock() {
        val mods = listOf(
            "cmd" to "⌘ Cmd",
            "opt" to "⌥ Opt",
            "ctrl" to "⌃ Ctrl",
            "shift" to "⇧ Shift"
        )
        for ((modKey, label) in mods) {
            lateinit var chip: TextView
            chip = makeHudChip(label, active = false) {
                if (latchedMods.contains(modKey)) {
                    latchedMods.remove(modKey)
                    styleChip(chip, false)
                } else {
                    latchedMods.add(modKey)
                    styleChip(chip, true)
                }
            }
            modButtons[modKey] = chip
            shortcutDockRow.addView(chip)
        }

        val keys = listOf(
            "escape" to "Esc",
            "tab" to "Tab",
            "left" to "←",
            "up" to "↑",
            "down" to "↓",
            "right" to "→"
        )
        for ((k, label) in keys) {
            shortcutDockRow.addView(makeHudChip(label, active = false) {
                client?.sendKey(k, consumeLatchedMods())
            })
        }

        val actions = listOf(
            "spotlight" to "🔍 Spotlight",
            "mission_control" to "⊞ Spaces",
            "app_switcher" to "⌘⇥ Apps",
            "copy" to "⌘C",
            "paste" to "⌘V",
            "undo" to "⌘Z",
            "vol_down" to "🔉",
            "vol_up" to "🔊"
        )
        for ((act, label) in actions) {
            shortcutDockRow.addView(makeHudChip(label, active = false) {
                client?.sendAction(act)
            })
        }
    }

    private fun consumeLatchedMods(): List<String> {
        val list = latchedMods.toList()
        latchedMods.clear()
        modButtons.values.forEach { styleChip(it, false) }
        return list
    }

    private fun makeHudChip(label: String, active: Boolean, onClick: () -> Unit): TextView {
        val density = resources.displayMetrics.density
        return TextView(this).apply {
            text = label
            textSize = 12f
            setTypeface(typeface, android.graphics.Typeface.BOLD)
            setPadding((12 * density).toInt(), (7 * density).toInt(), (12 * density).toInt(), (7 * density).toInt())
            val lp = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
            lp.marginEnd = (6 * density).toInt()
            layoutParams = lp
            isClickable = true
            isFocusable = true
            styleChip(this, active)
            setOnClickListener { onClick() }
        }
    }

    private fun styleChip(view: TextView, active: Boolean) {
        val density = resources.displayMetrics.density
        view.setTextColor(Color.WHITE)
        view.background = GradientDrawable().apply {
            if (active) {
                colors = intArrayOf(Color.parseColor("#3B82F6"), Color.parseColor("#8B5CF6"))
                orientation = GradientDrawable.Orientation.TL_BR
            } else {
                setColor(Color.parseColor("#1EFFFFFF"))
                setStroke((1 * density).toInt(), Color.parseColor("#24FFFFFF"))
            }
            cornerRadius = 10f * density
        }
    }

    // MARK: - Keyboard Handling (Soft + Hardware Keyboards)

    private fun toggleSoftKeyboard() {
        val imm = getSystemService(INPUT_METHOD_SERVICE) as InputMethodManager
        keyboardOpen = !keyboardOpen
        styleChip(keyboardBtn, keyboardOpen)
        if (keyboardOpen) {
            hiddenKeyboardInput.requestFocus()
            imm.showSoftInput(hiddenKeyboardInput, InputMethodManager.SHOW_IMPLICIT)
        } else {
            imm.hideSoftInputFromWindow(hiddenKeyboardInput.windowToken, 0)
            mirrorSurface.requestFocus()
        }
    }

    private fun setupKeyboardBridge() {
        hiddenKeyboardInput.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
            override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {}
            override fun afterTextChanged(s: Editable?) {
                if (ignoreNextTextChange || s == null) return
                val text = s.toString()
                if (text.isNotEmpty()) {
                    ignoreNextTextChange = true
                    s.clear()
                    ignoreNextTextChange = false
                    client?.sendText(text, consumeLatchedMods())
                }
            }
        })

        hiddenKeyboardInput.setOnKeyListener { _, keyCode, event ->
            handleHardwareOrImeKey(keyCode, event)
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && !hiddenKeyboardInput.hasFocus()) {
            if (handleHardwareOrImeKey(event.keyCode, event)) return true
        }
        return super.dispatchKeyEvent(event)
    }

    private fun handleHardwareOrImeKey(keyCode: Int, event: KeyEvent): Boolean {
        if (event.action != KeyEvent.ACTION_DOWN) return false
        val special = when (keyCode) {
            KeyEvent.KEYCODE_DEL -> "backspace"
            KeyEvent.KEYCODE_FORWARD_DEL -> "delete"
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> "enter"
            KeyEvent.KEYCODE_TAB -> "tab"
            KeyEvent.KEYCODE_ESCAPE -> "escape"
            KeyEvent.KEYCODE_DPAD_LEFT -> "left"
            KeyEvent.KEYCODE_DPAD_RIGHT -> "right"
            KeyEvent.KEYCODE_DPAD_UP -> "up"
            KeyEvent.KEYCODE_DPAD_DOWN -> "down"
            else -> null
        }
        if (special != null) {
            client?.sendKey(special, consumeLatchedMods())
            return true
        }
        if (event.unicodeChar != 0 && !hiddenKeyboardInput.hasFocus()) {
            val ch = event.unicodeChar.toChar().toString()
            val mods = mutableListOf<String>().apply {
                addAll(consumeLatchedMods())
                if (event.isMetaPressed) add("cmd")
                if (event.isAltPressed) add("opt")
                if (event.isCtrlPressed) add("ctrl")
            }
            client?.sendText(ch, mods)
            return true
        }
        return false
    }

    // MARK: - MacMirrorClient.Listener

    override fun onConnecting() {
        mainHandler.post {
            setStatus("#F59E0B", "Connecting…")
        }
    }

    override fun onAuthenticated(hostName: String, macWidth: Int, macHeight: Int) {
        mainHandler.post {
            pinDialog?.dismiss()
            pinDialog = null
            mirrorSurface.setMacDimensions(macWidth, macHeight)
            setStatus("#22C55E", "Mirroring · $hostName")
            getSharedPreferences("macmirror", MODE_PRIVATE).edit()
                .putString("last_pin", currentPin)
                .apply()
        }
    }

    override fun onPinRequired(hostName: String, errorMessage: String?) {
        mainHandler.post {
            setStatus("#F59E0B", "PIN Required")
            showPinPrompt(hostName, errorMessage)
        }
    }

    override fun onMetadata(macWidth: Int, macHeight: Int) {
        mainHandler.post {
            mirrorSurface.setMacDimensions(macWidth, macHeight)
        }
    }

    override fun onFrame(jpegBytes: ByteArray) {
        mirrorSurface.submitFrame(jpegBytes)
    }

    override fun onLatency(rttMs: Int) {
        mainHandler.post {
            setStatus("#22C55E", "Mirroring · ${rttMs}ms")
        }
    }

    override fun onDisconnected(reason: String) {
        mainHandler.post {
            if (isDestroyedFlag) return@post
            setStatus("#EF4444", "Reconnecting…")
            mainHandler.removeCallbacks(reconnectRunnable)
            mainHandler.postDelayed(reconnectRunnable, 1000L)
        }
    }

    private fun setStatus(hexColor: String, text: String) {
        statusDot.background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(Color.parseColor(hexColor))
        }
        statusLabel.text = text
    }

    private fun showPinPrompt(hostName: String, errorMessage: String?) {
        if (isFinishing || isDestroyedFlag) return
        pinDialog?.dismiss()

        val input = EditText(this).apply {
            hint = "Enter 4-digit PIN"
            inputType = InputType.TYPE_CLASS_NUMBER
            setTextColor(Color.WHITE)
            setHintTextColor(Color.GRAY)
            setPadding(48, 32, 48, 32)
        }

        val message = if (!errorMessage.isNullOrBlank()) {
            "$errorMessage\n\nCheck the PIN shown in MacMirror on $hostName."
        } else {
            "Enter the 4-digit pairing PIN shown in MacMirror on $hostName."
        }

        pinDialog = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)
            .setTitle("Pair with $hostName")
            .setMessage(message)
            .setView(input)
            .setCancelable(false)
            .setPositiveButton("Connect") { _, _ ->
                currentPin = input.text.toString().trim()
                client?.submitPin(currentPin)
            }
            .setNegativeButton("Cancel") { _, _ ->
                finish()
            }
            .show()
    }
}
