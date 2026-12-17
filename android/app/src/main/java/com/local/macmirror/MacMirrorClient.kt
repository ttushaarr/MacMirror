package com.local.macmirror

import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.SecureRandom
import java.util.Base64
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Lightweight RFC 6455 WebSocket client tailored for MacMirror's single-port server.
 * Delivers raw JPEG frames directly to the renderer with zero third-party network dependencies.
 */
class MacMirrorClient(
    private val host: String,
    private val port: Int,
    private val pin: String,
    private val listener: Listener
) {
    interface Listener {
        fun onConnecting()
        fun onAuthenticated(hostName: String, macWidth: Int, macHeight: Int)
        fun onPinRequired(hostName: String, errorMessage: String?)
        fun onMetadata(macWidth: Int, macHeight: Int)
        fun onFrame(jpegBytes: ByteArray)
        fun onLatency(rttMs: Int)
        fun onDisconnected(reason: String)
    }

    private val running = AtomicBoolean(false)
    private val authenticated = AtomicBoolean(false)
    private val writeExecutor = Executors.newSingleThreadExecutor()
    private var pingScheduler: ScheduledExecutorService? = null
    private val random = SecureRandom()

    @Volatile
    private var socket: Socket? = null
    @Volatile
    private var outputStream: OutputStream? = null
    @Volatile
    private var currentHostName: String = host

    fun start() {
        if (!running.compareAndSet(false, true)) return
        listener.onConnecting()

        Thread({
            try {
                val s = Socket()
                s.tcpNoDelay = true
                s.keepAlive = true
                s.connect(InetSocketAddress(host, port), 5000)
                socket = s
                outputStream = s.getOutputStream()

                val input = DataInputStream(s.getInputStream())
                performHandshake(input, s.getOutputStream())
                readLoop(input)
            } catch (e: Exception) {
                if (running.get()) {
                    listener.onDisconnected(e.message ?: "Connection failed")
                }
            } finally {
                stopInternal()
            }
        }, "MacMirror-WS-Reader").start()
    }

    fun submitPin(newPin: String) {
        val deviceLabel = "${Build.MANUFACTURER.replaceFirstChar { it.uppercase() }} ${Build.MODEL}"
        sendJson(
            JSONObject()
                .put("type", "auth")
                .put("pin", newPin)
                .put("device", deviceLabel)
        )
    }

    fun sendControl(json: JSONObject) {
        if (!running.get() || !authenticated.get()) return
        sendJson(json)
    }

    fun sendText(text: String, mods: List<String>) {
        if (!running.get() || !authenticated.get() || text.isEmpty()) return
        sendJson(
            JSONObject()
                .put("type", "text")
                .put("text", text)
                .put("mods", JSONArray(mods))
        )
    }

    fun sendKey(key: String, mods: List<String>) {
        if (!running.get() || !authenticated.get()) return
        sendJson(
            JSONObject()
                .put("type", "key")
                .put("key", key)
                .put("mods", JSONArray(mods))
        )
    }

    fun sendAction(action: String) {
        if (!running.get() || !authenticated.get()) return
        sendJson(
            JSONObject()
                .put("type", "action")
                .put("action", action)
        )
    }

    fun stop() {
        if (!running.getAndSet(false)) return
        stopInternal()
    }

    private fun stopInternal() {
        running.set(false)
        authenticated.set(false)
        pingScheduler?.shutdownNow()
        pingScheduler = null
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
        outputStream = null
        writeExecutor.shutdownNow()
    }

    private fun performHandshake(input: InputStream, output: OutputStream) {
        val keyBytes = ByteArray(16)
        random.nextBytes(keyBytes)
        val wsKey = Base64.getEncoder().encodeToString(keyBytes)

        val request = buildString {
            append("GET /ws HTTP/1.1\r\n")
            append("Host: $host:$port\r\n")
            append("Upgrade: websocket\r\n")
            append("Connection: Upgrade\r\n")
            append("Sec-WebSocket-Key: $wsKey\r\n")
            append("Sec-WebSocket-Version: 13\r\n\r\n")
        }
        output.write(request.toByteArray(Charsets.UTF_8))
        output.flush()

        val headerBuf = ByteArrayOutputStream()
        var matched = 0
        val target = byteArrayOf('\r'.code.toByte(), '\n'.code.toByte(), '\r'.code.toByte(), '\n'.code.toByte())
        while (matched < 4) {
            val b = input.read()
            if (b == -1) throw EOFException("Server closed during handshake")
            headerBuf.write(b)
            if (b.toByte() == target[matched]) {
                matched++
            } else {
                matched = if (b.toByte() == target[0]) 1 else 0
            }
            if (headerBuf.size() > 16384) throw IllegalStateException("HTTP header too large")
        }

        val headerStr = headerBuf.toString(Charsets.UTF_8.name())
        val firstLine = headerStr.lineSequence().firstOrNull() ?: ""
        if (!firstLine.contains("101")) {
            throw IllegalStateException("WebSocket upgrade failed: $firstLine")
        }
    }

    private fun readLoop(input: DataInputStream) {
        var fragOpcode = 0
        val fragBuffer = ByteArrayOutputStream()

        while (running.get()) {
            val b0 = input.readUnsignedByte()
            val b1 = input.readUnsignedByte()

            val fin = (b0 and 0x80) != 0
            val opcode = b0 and 0x0F
            val masked = (b1 and 0x80) != 0
            var length = (b1 and 0x7F).toLong()

            if (length == 126L) {
                length = input.readUnsignedShort().toLong()
            } else if (length == 127L) {
                length = input.readLong()
            }

            if (length < 0 || length > 32L * 1024L * 1024L) {
                throw IllegalStateException("Invalid WebSocket frame size: $length")
            }

            val maskKey = if (masked) {
                ByteArray(4).also { input.readFully(it) }
            } else {
                null
            }

            val payload = ByteArray(length.toInt())
            input.readFully(payload)
            if (maskKey != null) {
                for (i in payload.indices) {
                    payload[i] = (payload[i].toInt() xor maskKey[i and 3].toInt()).toByte()
                }
            }

            when (opcode) {
                0x8 -> { // Close
                    listener.onDisconnected("Closed by Mac")
                    return
                }
                0x9 -> { // Ping -> Pong
                    sendRawFrame(0xA, payload)
                }
                0xA -> { // Pong
                }
                0x1, 0x2 -> { // Text or Binary
                    if (fin) {
                        dispatchFrame(opcode, payload)
                    } else {
                        fragOpcode = opcode
                        fragBuffer.reset()
                        fragBuffer.write(payload)
                    }
                }
                0x0 -> { // Continuation
                    if (fragOpcode != 0) {
                        fragBuffer.write(payload)
                        if (fin) {
                            val full = fragBuffer.toByteArray()
                            val op = fragOpcode
                            fragOpcode = 0
                            fragBuffer.reset()
                            dispatchFrame(op, full)
                        }
                    }
                }
            }
        }
    }

    private fun dispatchFrame(opcode: Int, payload: ByteArray) {
        if (opcode == 0x2) {
            listener.onFrame(payload)
        } else if (opcode == 0x1) {
            val text = String(payload, Charsets.UTF_8)
            handleTextMessage(text)
        }
    }

    private fun handleTextMessage(raw: String) {
        val json = try {
            JSONObject(raw)
        } catch (_: Exception) {
            return
        }

        when (json.optString("type")) {
            "hello" -> {
                val pinRequired = json.optBoolean("pinRequired", true)
                val w = json.optInt("width", 1728)
                val h = json.optInt("height", 1117)
                currentHostName = json.optString("hostName", host).ifBlank { host }

                if (!pinRequired) {
                    authenticated.set(true)
                    startPingLoop()
                    listener.onAuthenticated(currentHostName, w, h)
                } else if (pin.isNotBlank()) {
                    submitPin(pin)
                } else {
                    listener.onPinRequired(currentHostName, null)
                }
            }
            "auth_ok" -> {
                authenticated.set(true)
                val w = json.optInt("width", 1728)
                val h = json.optInt("height", 1117)
                startPingLoop()
                listener.onAuthenticated(currentHostName, w, h)
            }
            "auth_err" -> {
                authenticated.set(false)
                val msg = json.optString("message", "Incorrect PIN")
                listener.onPinRequired(currentHostName, msg)
            }
            "meta" -> {
                val w = json.optInt("width", 1728)
                val h = json.optInt("height", 1117)
                listener.onMetadata(w, h)
            }
            "pong" -> {
                val t = json.optLong("t", 0L)
                if (t > 0L) {
                    val rtt = (System.currentTimeMillis() - t).toInt().coerceAtLeast(0)
                    listener.onLatency(rtt)
                }
            }
        }
    }

    private fun startPingLoop() {
        pingScheduler?.shutdownNow()
        val sched = Executors.newSingleThreadScheduledExecutor()
        pingScheduler = sched
        sched.scheduleAtFixedRate({
            if (running.get() && authenticated.get()) {
                sendJson(JSONObject().put("type", "ping").put("t", System.currentTimeMillis()))
            }
        }, 1, 3, TimeUnit.SECONDS)
    }

    private fun sendJson(json: JSONObject) {
        val bytes = json.toString().toByteArray(Charsets.UTF_8)
        sendRawFrame(0x1, bytes)
    }

    private fun sendRawFrame(opcode: Int, payload: ByteArray) {
        if (!running.get() || writeExecutor.isShutdown) return
        try {
            writeExecutor.execute {
            val out = outputStream ?: return@execute
            try {
                val mask = ByteArray(4)
                random.nextBytes(mask)

                val len = payload.size
                val header = ByteArrayOutputStream()
                header.write(0x80 or opcode)
                when {
                    len < 126 -> header.write(0x80 or len)
                    len <= 65535 -> {
                        header.write(0x80 or 126)
                        header.write((len shr 8) and 0xFF)
                        header.write(len and 0xFF)
                    }
                    else -> {
                        header.write(0x80 or 127)
                        val len64 = len.toLong()
                        for (shift in 56 downTo 0 step 8) {
                            header.write(((len64 shr shift) and 0xFF).toInt())
                        }
                    }
                }
                header.write(mask)

                val maskedPayload = ByteArray(len)
                for (i in 0 until len) {
                    maskedPayload[i] = (payload[i].toInt() xor mask[i and 3].toInt()).toByte()
                }

                synchronized(out) {
                    out.write(header.toByteArray())
                    out.write(maskedPayload)
                    out.flush()
                }
            } catch (_: Exception) {
                // Reader thread will handle disconnect
            }
            }
        } catch (_: Exception) {
        }
    }
}
