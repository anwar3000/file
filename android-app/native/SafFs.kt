package ae.llct.pi_cloud

import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Point
import android.net.Uri
import android.os.Build
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.ByteArrayOutputStream
import java.io.FileInputStream

/**
 * A USB drive / card that the phone keeps private to its own Files app (Android gives apps only /mnt/media_rw/ID,
 * which they can not read). After the user allows it once (Android's "Allow access to this drive" screen),
 * Pi Cloud reads and writes it through Android's document access. The Dart side sees it as normal files under
 * /saf/<ID>/… (IOOverrides in safdrive.dart), so every screen works the same.
 */
object SafFs {
    private const val AUTH = "com.android.externalstorage.documents"
    private fun prefs(c: Context) = c.getSharedPreferences("saf_trees", Context.MODE_PRIVATE)

    /** the allowed tree of a drive, if the permission is still held */
    private val cache = java.util.concurrent.ConcurrentHashMap<String, Uri>()
    fun tree(c: Context, uuid: String): Uri? {
        cache[uuid]?.let { return it }
        val s = prefs(c).getString(uuid, null) ?: return null
        val u = Uri.parse(s)
        val held = c.contentResolver.persistedUriPermissions.any { it.uri == u && it.isReadPermission }
        if (held) cache[uuid] = u
        return if (held) u else null
    }

    fun save(c: Context, uri: Uri): String? {
        val id = DocumentsContract.getTreeDocumentId(uri)          // "7E76-1D20:" for the drive's top
        val uuid = id.substringBefore(':')
        if (id.substringAfter(':').isNotEmpty()) return null       // a sub-folder was picked, not the whole drive
        prefs(c).edit().putString(uuid, uri.toString()).apply()
        cache[uuid] = uri
        return uuid
    }

    /** Android's screen to allow the whole drive (opens at its top) */
    fun askIntent(c: Context, uuid: String): Intent {
        if (Build.VERSION.SDK_INT >= 29) {
            val sm = c.getSystemService(StorageManager::class.java)
            sm.storageVolumes.firstOrNull { it.uuid == uuid }?.let { return it.createOpenDocumentTreeIntent() }
        }
        val i = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
        if (Build.VERSION.SDK_INT >= 26) i.putExtra(DocumentsContract.EXTRA_INITIAL_URI, DocumentsContract.buildRootUri(AUTH, uuid))
        return i
    }

    /** "/saf/7E76-1D20/DCIM/a.jpg" → (uuid, "DCIM/a.jpg") */
    private fun split(path: String): Pair<String, String> {
        val p = path.removePrefix("/saf/").trimEnd('/')
        return Pair(p.substringBefore('/'), if (p.contains('/')) p.substringAfter('/') else "")
    }

    private fun docUri(c: Context, path: String): Uri? {
        val (uuid, rel) = split(path)
        val t = tree(c, uuid) ?: return null
        return DocumentsContract.buildDocumentUriUsingTree(t, "$uuid:$rel")
    }

    private val cols = arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED)
    private fun row(cu: Cursor): Map<String, Any> = mapOf(
        "name" to (cu.getString(0) ?: ""), "dir" to (cu.getString(1) == Document.MIME_TYPE_DIR),
        "size" to (if (cu.isNull(2)) 0L else cu.getLong(2)), "mtime" to (if (cu.isNull(3)) 0L else cu.getLong(3)))

    fun openPfd(c: Context, path: String): android.os.ParcelFileDescriptor? = docUri(c, path)?.let { c.contentResolver.openFileDescriptor(it, "r") }

    fun stat(c: Context, path: String): Map<String, Any>? {
        val u = docUri(c, path) ?: return null
        return try {
            c.contentResolver.query(u, cols, null, null, null)?.use { cu -> if (cu.moveToFirst()) row(cu) else null }
        } catch (_: Exception) { null }
    }

    fun list(c: Context, path: String): List<Map<String, Any>>? {
        val (uuid, rel) = split(path)
        val t = tree(c, uuid) ?: return null
        val ch = DocumentsContract.buildChildDocumentsUriUsingTree(t, "$uuid:$rel")
        return try {
            val out = ArrayList<Map<String, Any>>()
            c.contentResolver.query(ch, cols, null, null, null)?.use { cu -> while (cu.moveToNext()) out.add(row(cu)) }
            out
        } catch (_: Exception) { null }
    }

    fun read(c: Context, path: String, offset: Long, len: Int): ByteArray? {
        val u = docUri(c, path) ?: return null
        c.contentResolver.openFileDescriptor(u, "r")?.use { pfd ->
            FileInputStream(pfd.fileDescriptor).use { ins ->
                val chn = ins.channel
                chn.position(offset)
                val buf = java.nio.ByteBuffer.allocate(len)
                while (buf.hasRemaining()) { if (chn.read(buf) <= 0) break }
                return buf.array().copyOf(buf.position())
            }
        }
        return null
    }

    /** make a folder (and the ones above it) */
    fun mkdirs(c: Context, path: String): Boolean {
        val (uuid, rel) = split(path)
        val t = tree(c, uuid) ?: return false
        var cur = ""
        for (part in rel.split('/').filter { it.isNotEmpty() }) {
            val next = if (cur.isEmpty()) part else "$cur/$part"
            if (stat(c, "/saf/$uuid/$next") == null) {
                val parent = DocumentsContract.buildDocumentUriUsingTree(t, "$uuid:$cur")
                DocumentsContract.createDocument(c.contentResolver, parent, Document.MIME_TYPE_DIR, part) ?: return false
            }
            cur = next
        }
        return true
    }

    /** write bytes to a file (offset 0 = new file) */
    fun write(c: Context, path: String, bytes: ByteArray, append: Boolean): Boolean {
        val (uuid, rel) = split(path)
        val t = tree(c, uuid) ?: return false
        var u = docUri(c, path)
        if (!append || stat(c, path) == null) {
            if (stat(c, path) != null) try { DocumentsContract.deleteDocument(c.contentResolver, u!!) } catch (_: Exception) {}
            val dir = rel.substringBeforeLast('/', "")
            if (dir.isNotEmpty()) mkdirs(c, "/saf/$uuid/$dir")
            val parent = DocumentsContract.buildDocumentUriUsingTree(t, "$uuid:$dir")
            u = DocumentsContract.createDocument(c.contentResolver, parent, "application/octet-stream", rel.substringAfterLast('/')) ?: return false
        }
        c.contentResolver.openOutputStream(u!!, if (append) "wa" else "w")?.use { it.write(bytes) } ?: return false
        return true
    }

    fun delete(c: Context, path: String): Boolean {
        val u = docUri(c, path) ?: return false
        return try { DocumentsContract.deleteDocument(c.contentResolver, u) } catch (_: Exception) { false }
    }

    fun rename(c: Context, path: String, newName: String): Boolean {
        val u = docUri(c, path) ?: return false
        return try { DocumentsContract.renameDocument(c.contentResolver, u, newName) != null } catch (_: Exception) { false }
    }

    /** small JPEG preview */
    fun thumb(c: Context, path: String, sz: Int): ByteArray? {
        val u = docUri(c, path) ?: return null
        val video = Regex("\\.(mp4|mov|mkv|m4v|avi|3gp|mts|m2ts|webm|insv)$", RegexOption.IGNORE_CASE).containsMatchIn(path)
        var bmp: Bitmap? = try { DocumentsContract.getDocumentThumbnail(c.contentResolver, u, Point(sz, sz), null) } catch (_: Exception) { null }
        if (bmp == null) try {
            c.contentResolver.openFileDescriptor(u, "r")?.use { pfd ->
                if (video) {
                    val mr = android.media.MediaMetadataRetriever()
                    try {
                        mr.setDataSource(pfd.fileDescriptor)
                        bmp = if (Build.VERSION.SDK_INT >= 27) mr.getScaledFrameAtTime(1_000_000, android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC, sz, sz) else mr.frameAtTime
                    } finally { try { mr.release() } catch (_: Exception) {} }
                } else {
                    val o = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFileDescriptor(pfd.fileDescriptor, null, o)
                    var s = 1; while (o.outWidth / (s * 2) >= sz && o.outHeight / (s * 2) >= sz) s *= 2
                    android.system.Os.lseek(pfd.fileDescriptor, 0, android.system.OsConstants.SEEK_SET)
                    bmp = BitmapFactory.decodeFileDescriptor(pfd.fileDescriptor, null, BitmapFactory.Options().apply { inSampleSize = s })
                }
            }
        } catch (_: Exception) {}
        val b = bmp ?: return null
        val out = ByteArrayOutputStream()
        b.compress(Bitmap.CompressFormat.JPEG, 82, out)
        b.recycle()
        return out.toByteArray()
    }

    /** when a photo / video was taken (ms), 0 if unknown */
    fun taken(c: Context, path: String): Long {
        val u = docUri(c, path) ?: return 0L
        val ext = path.substringAfterLast('.', "").lowercase()
        return try {
            c.contentResolver.openFileDescriptor(u, "r")?.use { pfd ->
                if (ext in setOf("mp4", "mov", "m4v", "3gp", "mkv", "insv", "mts", "m2ts", "avi", "webm")) {
                    val mr = android.media.MediaMetadataRetriever()
                    try {
                        mr.setDataSource(pfd.fileDescriptor)
                        val d = mr.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DATE) ?: ""
                        val f = java.text.SimpleDateFormat("yyyyMMdd'T'HHmmss", java.util.Locale.US)
                        f.timeZone = java.util.TimeZone.getTimeZone("UTC")
                        val t = if (d.length >= 15) f.parse(d.substring(0, 15))?.time ?: 0L else 0L
                        if (t > 315532800000L) t else 0L
                    } finally { try { mr.release() } catch (_: Exception) {} }
                } else {
                    val ex = android.media.ExifInterface(pfd.fileDescriptor)
                    val d = ex.getAttribute(android.media.ExifInterface.TAG_DATETIME_ORIGINAL) ?: ex.getAttribute(android.media.ExifInterface.TAG_DATETIME) ?: ""
                    val f = java.text.SimpleDateFormat("yyyy:MM:dd HH:mm:ss", java.util.Locale.US)
                    val t = if (d.length >= 19) f.parse(d.substring(0, 19))?.time ?: 0L else 0L
                    if (t > 315532800000L) t else 0L
                }
            } ?: 0L
        } catch (_: Throwable) { 0L }
    }

    /** copy a document to a real file (for the video player, "Open with", Share) */
    fun copyOut(c: Context, path: String, dest: String): Boolean {
        val u = docUri(c, path) ?: return false
        c.contentResolver.openInputStream(u)?.use { ins -> java.io.File(dest).outputStream().use { ins.copyTo(it, 1 shl 20) } } ?: return false
        stat(c, path)?.let { (it["mtime"] as Long).takeIf { m -> m > 0 }?.let { m -> java.io.File(dest).setLastModified(m) } }
        return true
    }
}
