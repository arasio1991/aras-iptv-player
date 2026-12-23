package com.aras.aras_iptv

import android.content.Context
import android.util.Base64
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.math.BigInteger
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.RSAPrivateCrtKey
import java.security.interfaces.RSAPublicKey
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.RSAPublicKeySpec

// ADB wire command values. Each is the ASCII command read as a
// little-endian uint32 (e.g. bytes "CNXN" on the wire = 0x4E584E43).
private const val CMD_CNXN = 0x4E584E43
private const val CMD_AUTH = 0x48545541
private const val CMD_OPEN = 0x4E45504F
private const val CMD_OKAY = 0x59414B4F
private const val CMD_CLSE = 0x45534C43
private const val CMD_WRTE = 0x45545257

// AUTH packet subtypes (arg0).
private const val AUTH_TOKEN = 1
private const val AUTH_SIGNATURE = 2
private const val AUTH_RSAPUBLICKEY = 3

// CNXN handshake values (same as the adb client).
private const val CNXN_VERSION = 0x01000000
private const val CNXN_MAXDATA = 4096

// File in the app-private files dir holding the PKCS#8 RSA private
// key. filesDir is MODE_PRIVATE by construction, so no other app
// can read it. The TV shows this key's fingerprint in its allow
// dialog on first connect — that dialog is expected, not an error.
private const val KEY_FILE = "adb_rsa_key"

// Key name suffix sent with the public key blob. It is only
// informational (the TV dialog shows the fingerprint, not this).
private const val KEY_NAME = "aras-iptv@android"

/** Failure of any ADB step. The message always carries the cause
 *  (class + message); callers must surface it, never a silent null
 *  — same rule as the downloads channel (v3.1.1). */
class AdbException(message: String, cause: Throwable? = null) :
    Exception(message, cause)

/** One ADB wire message: 24-byte little-endian header + payload. */
private class AdbMessage(
    val command: Int,
    val arg0: Int,
    val arg1: Int,
    val data: ByteArray,
)

/**
 * Minimal ADB protocol client over a TCP socket (spike for the
 * phone-to-TV install feature). No external adb binary is used:
 * none exists on a phone, and the Dart adb packages all wrap one.
 *
 * Supported so far, deliberately minimal: connect (with the full
 * RSA auth loop), one shell command, disconnect. File sync and
 * `pm install` come with the full feature, reusing this transport.
 *
 * Every method blocks and MUST be called off the main thread
 * (the channel handler runs them on a worker thread). All socket
 * state is guarded by [synchronized] so only one operation runs
 * at a time.
 */
class AdbClient(context: Context) {
    private val appContext: Context = context.applicationContext

    private var socket: Socket? = null
    private var input: InputStream? = null
    private var output: OutputStream? = null
    private var nextLocalId = 1

    /**
     * Connects to an ADB daemon and completes authentication.
     * On first connect the TV shows the key-allow dialog; the
     * caller must give the user time to accept it (the channel
     * passes a 60s timeout for exactly this reason).
     */
    @Synchronized
    fun connect(host: String, port: Int, timeoutMs: Int = 10_000) {
        disconnect()
        val keyPair = loadOrCreateKeyPair(appContext)
        val sock = Socket()
        try {
            sock.connect(InetSocketAddress(host, port), timeoutMs)
            sock.soTimeout = timeoutMs
            val input = sock.getInputStream()
            val output = sock.getOutputStream()
            // Plain "host::" payload: shell_v2 is deliberately NOT
            // advertised — the RT41 target runs classic adbd and
            // the spike needs nothing v2 offers.
            writeMessage(
                output, CMD_CNXN, CNXN_VERSION, CNXN_MAXDATA,
                "host::".toByteArray(Charsets.UTF_8),
            )
            // Auth loop. adbd answers the first CNXN with either
            // CNXN (no auth needed) or AUTH TOKEN. On TOKEN we
            // sign; a second TOKEN means the signature was not
            // accepted, so we retry with the other hash; a third
            // TOKEN means the key is unknown, so we send the
            // public key (TV shows the allow dialog) and then
            // sign again once it is authorized.
            var authenticated = false
            var authStep = 0
            while (!authenticated) {
                val msg = readMessage(input)
                when (msg.command) {
                    CMD_CNXN -> {
                        socket = sock
                        this.input = input
                        this.output = output
                        authenticated = true
                    }
                    CMD_AUTH -> {
                        if (msg.arg0 != AUTH_TOKEN) {
                            throw AdbException(
                                "ADB: unexpected AUTH subtype ${msg.arg0}",
                            )
                        }
                        if (authStep > 10) {
                            throw AdbException(
                                "ADB: authentication failed " +
                                    "(too many attempts)",
                            )
                        }
                        when (authStep) {
                            0 -> signAndSend(
                                output, keyPair.private, msg.data,
                                "SHA256withRSA",
                            )
                            1 -> signAndSend(
                                output, keyPair.private, msg.data,
                                "SHA1withRSA",
                            )
                            2 -> writeMessage(
                                output, CMD_AUTH, AUTH_RSAPUBLICKEY, 0,
                                adbPublicKeyString(
                                    keyPair.public as RSAPublicKey,
                                ).toByteArray(Charsets.UTF_8),
                            )
                            else -> signAndSend(
                                output, keyPair.private, msg.data,
                                "SHA256withRSA",
                            )
                        }
                        authStep++
                    }
                    else -> throw AdbException(
                        "ADB: unexpected message 0x" +
                            msg.command.toString(16) +
                            " during connect",
                    )
                }
            }
        } catch (e: AdbException) {
            try {
                sock.close()
            } catch (_: Exception) {
            }
            throw e
        } catch (e: Exception) {
            try {
                sock.close()
            } catch (_: Exception) {
            }
            throw AdbException(
                "ADB: connect failed: " +
                    "${e.javaClass.simpleName}: ${e.message}",
                e,
            )
        }
    }

    /**
     * Runs [command] through the shell service and returns its
     * combined output (stdout+stderr, as one text block) once the
     * server closes the stream.
     */
    @Synchronized
    fun shell(command: String, timeoutMs: Int = 30_000): String {
        val sock = socket ?: throw AdbException("ADB: not connected")
        val input = this.input ?: throw AdbException("ADB: not connected")
        val output = this.output ?: throw AdbException("ADB: not connected")
        try {
            sock.soTimeout = timeoutMs
            val localId = nextLocalId++
            writeMessage(
                output, CMD_OPEN, localId, 0,
                "shell:$command".toByteArray(Charsets.UTF_8),
            )
            var remoteId = -1
            val collected = StringBuilder()
            var done = false
            while (!done) {
                val msg = readMessage(input)
                when (msg.command) {
                    CMD_OKAY -> {
                        // OPEN reply: arg0 is the server's id for
                        // this stream, arg1 echoes our local id.
                        if (remoteId < 0) remoteId = msg.arg0
                    }
                    CMD_WRTE -> {
                        collected.append(String(msg.data, Charsets.UTF_8))
                        // Acknowledge every write, or the server
                        // stops sending (ADB flow control).
                        writeMessage(
                            output, CMD_OKAY, msg.arg1, msg.arg0,
                            ByteArray(0),
                        )
                    }
                    CMD_CLSE -> {
                        // Acknowledge the close (best effort —
                        // the peer may already be gone) and return.
                        try {
                            writeMessage(
                                output, CMD_CLSE, msg.arg1, msg.arg0,
                                ByteArray(0),
                            )
                        } catch (_: Exception) {
                        }
                        done = true
                    }
                    else -> throw AdbException(
                        "ADB: unexpected message 0x" +
                            msg.command.toString(16) +
                            " during shell",
                    )
                }
            }
            return collected.toString()
        } catch (e: AdbException) {
            throw e
        } catch (e: Exception) {
            throw AdbException(
                "ADB: shell failed: " +
                    "${e.javaClass.simpleName}: ${e.message}",
                e,
            )
        }
    }

    /** Closes the connection, if any. Safe to call when idle. */
    @Synchronized
    fun disconnect() {
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
        input = null
        output = null
    }

    // ---------------------------------------------------------------
    // Wire format: 24-byte little-endian header (command, arg0,
    // arg1, data length, data checksum, magic) + payload. The
    // checksum is the unsigned byte sum of the payload; magic is
    // command XOR 0xFFFFFFFF. Both are validated on receipt.
    // ---------------------------------------------------------------

    private fun writeMessage(
        out: OutputStream,
        command: Int,
        arg0: Int,
        arg1: Int,
        data: ByteArray,
    ) {
        var checksum = 0
        for (b in data) checksum += b.toInt() and 0xFF
        val header = ByteBuffer.allocate(24)
            .order(ByteOrder.LITTLE_ENDIAN)
        header.putInt(command)
        header.putInt(arg0)
        header.putInt(arg1)
        header.putInt(data.size)
        header.putInt(checksum)
        header.putInt(command.inv())
        out.write(header.array())
        if (data.isNotEmpty()) out.write(data)
        out.flush()
    }

    private fun readMessage(input: InputStream): AdbMessage {
        val header = ByteArray(24)
        readFully(input, header, 0, 24)
        val buf = ByteBuffer.wrap(header).order(ByteOrder.LITTLE_ENDIAN)
        val command = buf.int
        val arg0 = buf.int
        val arg1 = buf.int
        val dataLength = buf.int
        val checksum = buf.int
        val magic = buf.int
        if (magic != command.inv()) {
            throw AdbException(
                "ADB: bad message magic " +
                    "(command=0x${command.toString(16)})",
            )
        }
        if (dataLength < 0 || dataLength > 1024 * 1024) {
            throw AdbException("ADB: bad data length $dataLength")
        }
        val data = ByteArray(dataLength)
        if (dataLength > 0) readFully(input, data, 0, dataLength)
        var sum = 0
        for (b in data) sum += b.toInt() and 0xFF
        if (sum != checksum) {
            throw AdbException("ADB: bad data checksum")
        }
        return AdbMessage(command, arg0, arg1, data)
    }

    // readNBytes needs API 33+ but minSdk is 23, so the loop is
    // written out by hand instead.
    private fun readFully(
        input: InputStream,
        buf: ByteArray,
        off: Int,
        len: Int,
    ) {
        var read = 0
        while (read < len) {
            val n = input.read(buf, off + read, len - read)
            if (n < 0) {
                throw IOException(
                    "ADB: connection closed while reading",
                )
            }
            read += n
        }
    }

    // ---------------------------------------------------------------
    // RSA key handling.
    // ---------------------------------------------------------------

    private fun loadOrCreateKeyPair(context: Context): KeyPair {
        val file = File(context.filesDir, KEY_FILE)
        if (file.exists()) {
            try {
                val factory = KeyFactory.getInstance("RSA")
                val priv = factory.generatePrivate(
                    PKCS8EncodedKeySpec(file.readBytes()),
                )
                // The public key is derived from the private CRT
                // parameters, so only the private half is stored.
                val crt = priv as RSAPrivateCrtKey
                val pub = factory.generatePublic(
                    RSAPublicKeySpec(crt.modulus, crt.publicExponent),
                )
                return KeyPair(pub, priv)
            } catch (_: Exception) {
                // A corrupt key file is useless anyway (the TV
                // would prompt again for a fresh key), so drop it
                // and generate a new pair below.
                try {
                    file.delete()
                } catch (_: Exception) {
                }
            }
        }
        val gen = KeyPairGenerator.getInstance("RSA")
        gen.initialize(2048)
        val pair = gen.generateKeyPair()
        file.writeBytes(pair.private.encoded)
        return pair
    }

    private fun signAndSend(
        out: OutputStream,
        privateKey: PrivateKey,
        token: ByteArray,
        algorithm: String,
    ) {
        val sig = Signature.getInstance(algorithm)
        sig.initSign(privateKey)
        sig.update(token)
        writeMessage(out, CMD_AUTH, AUTH_SIGNATURE, 0, sig.sign())
    }

    /**
     * ADB-format RSA public key string, exactly as adbd expects:
     * base64 (no line wraps) of the binary blob, then a space and
     * a name. Blob layout, all uint32 little-endian:
     *
     *   len        modulus length in 32-bit words
     *   n0inv      (-1 / modulus[0]) mod 2^32
     *   modulus[]  modulus, little-endian words, len words
     *   rr[]       (2^(64*len)) mod modulus, little-endian words
     *   exponent   public exponent
     *
     * (R = 2^(32*len) is the Montgomery radix, so rr = R^2 mod N.)
     * No trailing newline or NUL is appended: the packet length
     * delimits the key, matching the reference clients.
     */
    private fun adbPublicKeyString(publicKey: RSAPublicKey): String {
        val modulus = publicKey.modulus
        val exponent = publicKey.publicExponent.intValueExact()
        val len = (modulus.bitLength() + 31) / 32
        // Least-significant word of the modulus (always odd, so
        // invertible mod 2^32).
        val n0 = modulus.and(BigInteger("FFFFFFFF", 16))
        val inv = n0.modInverse(BigInteger.ONE.shiftLeft(32))
        val n0inv = inv.negate().and(BigInteger("FFFFFFFF", 16))
        val rr = BigInteger.ONE.shiftLeft(64 * len).mod(modulus)
        val out = ByteBuffer.allocate(8 + 8 * len + 4)
            .order(ByteOrder.LITTLE_ENDIAN)
        out.putInt(len)
        out.putInt(n0inv.toInt())
        putLittleEndianWords(out, modulus, len)
        putLittleEndianWords(out, rr, len)
        out.putInt(exponent)
        return Base64.encodeToString(out.array(), Base64.NO_WRAP) +
            " " + KEY_NAME
    }

    // BigInteger serializes big-endian two's-complement (possibly
    // with a leading zero sign byte); ADB wants little-endian
    // words, zero-padded to exactly len words.
    private fun putLittleEndianWords(
        out: ByteBuffer,
        value: BigInteger,
        len: Int,
    ) {
        var bytes = value.toByteArray()
        if (bytes.isNotEmpty() && bytes[0] == 0.toByte()) {
            bytes = bytes.copyOfRange(1, bytes.size)
        }
        val reversed = bytes.reversedArray()
        for (i in 0 until len * 4) {
            out.put(if (i < reversed.size) reversed[i] else 0)
        }
    }
}
