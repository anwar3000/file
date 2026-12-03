package ae.llct.pi_cloud

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.os.Build
import android.os.Environment
import java.io.File
import java.io.FileOutputStream

/**
 * Copies phone photos / videos to a USB drive (or SD card) the user picked with Android's folder picker.
 * Android 11+ only lets apps write there through the Storage Access Framework (document URIs), not file paths.
 * Keeps a small cache of folders and their files so "already copied?" checks don't hit the drive every time.
 */
object UsbCopy {
    private val dirs = HashMap<String, Uri>()                       // tree|rel -> folder document
    private val listing = HashMap<String, HashMap<String, Long>>()  // tree|rel -> name -> size
    @Volatile var stop = false

    private val direct = HashMap<String, File?>()                    // tree -> real folder when we may write to it directly
    private val fileListing = HashMap<String, HashMap<String, Long>>() // folder path -> name -> size

    fun reset() { dirs.clear(); listing.clear(); direct.clear(); fileListing.clear(); stop = false }

    /**
     * Fast path: with "All files access" the drive can be written like a normal folder (no document provider in
     * between — several times faster for big videos). The picked folder "1A2B-3C4D:Backups" is /storage/1A2B-3C4D/Backups.
     * Checked once by writing a tiny test file; otherwise the normal (slower) document way is used.
     */
    private fun directRoot(tree: Uri): File? {
        val k = tree.toString()
        if (direct.containsKey(k)) return direct[k]   // checked once per copy run
        val r: File? = try {
            if (Build.VERSION.SDK_INT < 30 || !Environment.isExternalStorageManager()) null else {
                val id = DocumentsContract.getTreeDocumentId(tree)
                val vol = id.substringBefore(':'); val sub = id.substringAfter(':', "")
                val base = if (vol == "primary") Environment.getExternalStorageDirectory() else File("/storage/$vol")
                val dir = if (sub.isEmpty()) base else File(base, sub)
                if (!dir.isDirectory) null else {
                    val t = File(dir, ".picloud-write-test")
                    FileOutputStream(t).use { it.write(1) }
                    t.delete()
                    dir
                }
            }
        } catch (_: Exception) { null }
        direct[k] = r
        return r
    }

    fun isDirect(tree: Uri): Boolean = directRoot(tree) != null

    /** Readable as a normal folder (a camera card may be read-only, so no write test here). */
    private fun readRoot(tree: Uri): File? = try {
        if (Build.VERSION.SDK_INT < 30 || !Environment.isExternalStorageManager()) null else {
            val id = DocumentsContract.getTreeDocumentId(tree)
            val vol = id.substringBefore(':'); val sub = id.substringAfter(':', "")
            val base = if (vol == "primary") Environment.getExternalStorageDirectory() else File("/storage/$vol")
            val dir = if (sub.isEmpty()) base else File(base, sub)
            if (dir.isDirectory && dir.listFiles() != null) dir else null
        }
    } catch (_: Exception) { null }

    private val skipDirs = setOf("android", "lost.dir", "system volume information", "\$recycle.bin", ".trashes", ".spotlight-v100", ".fseventsd")

    /** Every file under a picked folder (card, camera, phone folder): uri, rel path, size, date (seconds). */
    fun scan(ctx: Context, tree: Uri): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        readRoot(tree)?.let { root ->
            fun walk(d: File, rel: String) {
                for (f in d.listFiles() ?: return) {
                    if (f.name.startsWith(".")) continue
                    if (f.isDirectory) { if (f.name.lowercase() !in skipDirs) walk(f, if (rel.isEmpty()) f.name else "$rel/${f.name}") }
                    else out.add(mapOf("u" to Uri.fromFile(f).toString(), "rel" to (if (rel.isEmpty()) f.name else "$rel/${f.name}"),
                                       "size" to f.length(), "mtime" to f.lastModified() / 1000))
                }
            }
            walk(root, "")
            return out
        }
        val cr = ctx.contentResolver
        fun walkDoc(docId: String, rel: String) {
            val q = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId)
            cr.query(q, arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED), null, null, null)?.use {
                while (it.moveToNext()) {
                    val id = it.getString(0); val name = it.getString(1) ?: continue
                    if (name.startsWith(".")) continue
                    val r = if (rel.isEmpty()) name else "$rel/$name"
                    if (it.getString(2) == Document.MIME_TYPE_DIR) { if (name.lowercase() !in skipDirs) walkDoc(id, r) }
                    else out.add(mapOf("u" to DocumentsContract.buildDocumentUriUsingTree(tree, id).toString(), "rel" to r,
                                       "size" to (if (it.isNull(3)) -1L else it.getLong(3)), "mtime" to (if (it.isNull(4)) 0L else it.getLong(4) / 1000)))
                }
            }
        }
        walkDoc(DocumentsContract.getTreeDocumentId(tree), "")
        return out
    }

    /** Is <rel>/<name> on the drive with this size? (checked again right before freeing phone space) */
    fun has(ctx: Context, tree: Uri, rel: String, name: String, size: Long): Boolean {
        directRoot(tree)?.let { root ->
            val f = File(if (rel.isBlank()) root else File(root, rel), name)
            return f.isFile && (size < 0 || f.length() == size)
        }
        return try {
            val cr = ctx.contentResolver
            var cur = DocumentsContract.getTreeDocumentId(tree)
            for (part in rel.split('/').filter { it.isNotBlank() }) {
                cur = children(cr, tree, DocumentsContract.buildDocumentUriUsingTree(tree, cur))
                    .firstOrNull { it.third.first == Document.MIME_TYPE_DIR && it.second.equals(part, ignoreCase = true) }?.first ?: return false
            }
            children(cr, tree, DocumentsContract.buildDocumentUriUsingTree(tree, cur)).any { it.second == name && (size < 0 || it.third.second == size) }
        } catch (_: Exception) { false }
    }

    private fun copyDirect(ctx: Context, root: File, rel: String, name: String, src: Uri, mtime: Long, progress: (Long) -> Unit): String {
        val cr = ctx.contentResolver
        val d = if (rel.isBlank()) root else File(root, rel)
        if (!d.isDirectory && !d.mkdirs()) return if (root.isDirectory) "error:Cannot create folder $rel" else "gone"
        val have = fileListing.getOrPut(d.path) { HashMap<String, Long>().also { m -> d.listFiles()?.forEach { f -> if (f.isFile) m[f.name] = f.length() } } }
        val size = sizeOf(cr, src)
        val existing = have[name]
        if (existing != null && (size < 0 || existing == size)) return "skipped"
        val target = if (existing == null) name else {
            val dot = name.lastIndexOf('.')
            var n = 1; var t: String
            do { t = if (dot > 0) "${name.substring(0, dot)} ($n)${name.substring(dot)}" else "$name ($n)"; n++ } while (have.containsKey(t))
            t
        }
        val out = File(d, target)
        val part = File(d, ".$target.picloud-part")
        try {
            var done = 0L
            var last = System.currentTimeMillis()
            cr.openInputStream(src).use { inp ->
                FileOutputStream(part).use { os ->
                    if (inp == null) throw Exception("Cannot open file")
                    val buf = ByteArray(4 shl 20)
                    while (true) {
                        if (stop) throw InterruptedException()
                        val r = inp.read(buf)
                        if (r < 0) break
                        os.write(buf, 0, r)
                        done += r
                        val now = System.currentTimeMillis()
                        if (now - last > 400) { last = now; progress(done) }
                    }
                }
            }
            if (!part.renameTo(out)) throw Exception("Cannot save $target")
            if (mtime > 0) out.setLastModified(mtime * 1000)
            progress(done)
            have[target] = done
            return "copied:$done"
        } catch (e: InterruptedException) {
            part.delete(); return "stopped"     // our own unfinished copy
        } catch (e: Exception) {
            part.delete()
            if (!root.isDirectory) return "gone"
            val m = e.message ?: e.javaClass.simpleName
            return "error:" + (if (m.contains("ENOSPC") || m.contains("No space")) "USB drive is full" else m)
        }
    }

    private fun root(tree: Uri): Uri = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))

    /** Drive still plugged in and still allowed? */
    fun ok(ctx: Context, tree: Uri): Boolean = try {
        ctx.contentResolver.query(root(tree), arrayOf(Document.COLUMN_DOCUMENT_ID), null, null, null)?.use { it.moveToFirst() } ?: false
    } catch (_: Exception) { false }

    fun name(ctx: Context, tree: Uri): String = try {
        ctx.contentResolver.query(root(tree), arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: "USB drive"
    } catch (_: Exception) { "USB drive" }

    private fun children(cr: ContentResolver, tree: Uri, dir: Uri): List<Triple<String, String, Pair<String, Long>>> {
        val out = ArrayList<Triple<String, String, Pair<String, Long>>>()
        val q = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(dir))
        cr.query(q, arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE), null, null, null)?.use {
            while (it.moveToNext()) out.add(Triple(it.getString(0), it.getString(1) ?: "", Pair(it.getString(2) ?: "", if (it.isNull(3)) -1L else it.getLong(3))))
        }
        return out
    }

    /** Folder for "a/b/c" under the picked folder, made if needed. */
    private fun dir(cr: ContentResolver, tree: Uri, rel: String): Uri {
        var cur = root(tree)
        var key = tree.toString()
        for (part in rel.split('/').filter { it.isNotBlank() }) {
            key += "/$part"
            val cached = dirs[key]
            if (cached != null) { cur = cached; continue }
            val found = children(cr, tree, cur).firstOrNull { it.third.first == Document.MIME_TYPE_DIR && it.second.equals(part, ignoreCase = true) }
            cur = if (found != null) DocumentsContract.buildDocumentUriUsingTree(tree, found.first)
                  else DocumentsContract.createDocument(cr, cur, Document.MIME_TYPE_DIR, part) ?: throw Exception("Cannot create folder $part")
            dirs[key] = cur
        }
        return cur
    }

    @Volatile private var srcSize = -1L   // size of the file being copied, when the caller knows it
    private fun sizeOf(cr: ContentResolver, src: Uri): Long = if (srcSize >= 0) srcSize else try {
        cr.query(src, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else -1L } ?: -1L
    } catch (_: Exception) { -1L }

    /**
     * Copy one file. Returns "copied:<bytes>", "skipped" (same name and size already there), "stopped",
     * "gone" (drive unplugged / permission lost) or "error:<message>".
     */
    fun copy(ctx: Context, tree: Uri, rel: String, name: String, src: Uri, mtime: Long, knownSize: Long, progress: (Long) -> Unit): String {
        val cr = ctx.contentResolver
        if (!ok(ctx, tree)) return "gone"
        srcSize = knownSize
        directRoot(tree)?.let { return copyDirect(ctx, it, rel, name, src, mtime, progress) }
        var out: Uri? = null
        try {
            val d = dir(cr, tree, rel)
            val key = "$tree|$rel"
            val have = listing.getOrPut(key) { HashMap<String, Long>().also { m -> for (c in children(cr, tree, d)) if (c.third.first != Document.MIME_TYPE_DIR) m[c.second] = c.third.second } }
            val size = sizeOf(cr, src)
            val existing = have[name]
            if (existing != null && (size < 0 || existing == size)) return "skipped"
            val target = if (existing == null) name else {   // different file with the same name: keep both
                val dot = name.lastIndexOf('.')
                var n = 1; var t: String
                do { t = if (dot > 0) "${name.substring(0, dot)} ($n)${name.substring(dot)}" else "$name ($n)"; n++ } while (have.containsKey(t))
                t
            }
            val ext = target.substringAfterLast('.', "").lowercase()
            val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
            val outUri = DocumentsContract.createDocument(cr, d, mime, target) ?: return "error:Cannot create $target"
            out = outUri
            var done = 0L
            var last = System.currentTimeMillis()
            cr.openInputStream(src).use { inp ->
                cr.openOutputStream(outUri, "w").use { os ->
                    if (inp == null || os == null) throw Exception("Cannot open file")
                    val buf = ByteArray(1 shl 20)
                    while (true) {
                        if (stop) throw InterruptedException()
                        val r = inp.read(buf)
                        if (r < 0) break
                        os.write(buf, 0, r)
                        done += r
                        val now = System.currentTimeMillis()
                        if (now - last > 400) { last = now; progress(done) }
                    }
                }
            }
            progress(done)
            have[target] = done
            return "copied:$done"
        } catch (e: InterruptedException) {
            out?.let { try { DocumentsContract.deleteDocument(cr, it) } catch (_: Exception) {} } // our own unfinished copy
            return "stopped"
        } catch (e: Exception) {
            out?.let { try { DocumentsContract.deleteDocument(cr, it) } catch (_: Exception) {} }
            if (!ok(ctx, tree)) return "gone"
            val m = e.message ?: e.javaClass.simpleName
            return "error:" + (if (m.contains("ENOSPC") || m.contains("No space")) "USB drive is full" else m)
        }
    }
}
