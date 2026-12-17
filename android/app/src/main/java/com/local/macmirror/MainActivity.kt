package com.local.macmirror

import android.content.Intent
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.appcompat.app.AppCompatActivity

class MainActivity : AppCompatActivity() {

    private lateinit var scanBadge: TextView
    private lateinit var emptyDiscoveryText: TextView
    private lateinit var discoveredList: LinearLayout
    private lateinit var hostInput: EditText
    private lateinit var portInput: EditText
    private lateinit var pinInput: EditText
    private lateinit var connectButton: Button

    private var discovery: MacDiscovery? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)

        scanBadge = findViewById(R.id.scanBadge)
        emptyDiscoveryText = findViewById(R.id.emptyDiscoveryText)
        discoveredList = findViewById(R.id.discoveredList)
        hostInput = findViewById(R.id.hostInput)
        portInput = findViewById(R.id.portInput)
        pinInput = findViewById(R.id.pinInput)
        connectButton = findViewById(R.id.connectButton)

        val prefs = getSharedPreferences("macmirror", MODE_PRIVATE)
        hostInput.setText(prefs.getString("last_host", ""))
        portInput.setText(prefs.getInt("last_port", 8420).toString())
        pinInput.setText(prefs.getString("last_pin", ""))

        connectButton.setOnClickListener {
            val host = hostInput.text.toString().trim()
            val port = portInput.text.toString().trim().toIntOrNull() ?: 8420
            val pin = pinInput.text.toString().trim()
            if (host.isEmpty()) {
                Toast.makeText(this, "Enter your Mac's IP address or tap a discovered Mac", Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }
            launchMirror(host, port, pin)
        }

        discovery = MacDiscovery(this) { macs ->
            renderDiscoveredMacs(macs)
        }
    }

    override fun onResume() {
        super.onResume()
        discovery?.start()
    }

    override fun onPause() {
        super.onPause()
        discovery?.stop()
    }

    private fun renderDiscoveredMacs(macs: List<DiscoveredMac>) {
        discoveredList.removeAllViews()
        if (macs.isEmpty()) {
            emptyDiscoveryText.visibility = View.VISIBLE
            scanBadge.text = "Scanning…"
            return
        }

        emptyDiscoveryText.visibility = View.GONE
        scanBadge.text = "${macs.size} Found"

        val density = resources.displayMetrics.density
        for (mac in macs) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                val padH = (14 * density).toInt()
                val padV = (12 * density).toInt()
                setPadding(padH, padV, padH, padV)
                background = GradientDrawable().apply {
                    setColor(Color.parseColor("#182133"))
                    setStroke((1 * density).toInt(), Color.parseColor("#3B82F6"))
                    cornerRadius = 12f * density
                }
                val lp = LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                )
                lp.topMargin = (8 * density).toInt()
                layoutParams = lp
                isClickable = true
                isFocusable = true
            }

            val infoCol = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
            }

            val title = TextView(this).apply {
                text = mac.serviceName
                setTextColor(Color.parseColor("#F8FAFC"))
                textSize = 15f
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            }

            val subtitle = TextView(this).apply {
                text = "${mac.host}:${mac.port}"
                setTextColor(Color.parseColor("#94A3B8"))
                textSize = 12f
            }

            val tapLabel = TextView(this).apply {
                text = "Connect →"
                setTextColor(Color.parseColor("#60A5FA"))
                textSize = 13f
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            }

            infoCol.addView(title)
            infoCol.addView(subtitle)
            row.addView(infoCol)
            row.addView(tapLabel)

            row.setOnClickListener {
                hostInput.setText(mac.host)
                portInput.setText(mac.port.toString())
                val pin = pinInput.text.toString().trim()
                launchMirror(mac.host, mac.port, pin)
            }

            discoveredList.addView(row)
        }
    }

    private fun launchMirror(host: String, port: Int, pin: String) {
        getSharedPreferences("macmirror", MODE_PRIVATE).edit()
            .putString("last_host", host)
            .putInt("last_port", port)
            .putString("last_pin", pin)
            .apply()

        val intent = Intent(this, MirrorActivity::class.java).apply {
            putExtra(MirrorActivity.EXTRA_HOST, host)
            putExtra(MirrorActivity.EXTRA_PORT, port)
            putExtra(MirrorActivity.EXTRA_PIN, pin)
        }
        startActivity(intent)
    }
}
