package ae.llct.pi_cloud

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import java.util.concurrent.Executors
import android.graphics.Bitmap
import android.media.ThumbnailUtils
import java.io.ByteArrayOutputStream
import java.io.File
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.provider.DocumentsContract
import android.os.PowerManager
import android.os.StatFs
import android.os.storage.StorageManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // ---- "Share → Pi Cloud" from Gallery, Files, a browser…: the files are copied in, the app asks where to upload ----
    private var shareCh: MethodChannel? = null
    private val shared = mutableListOf<Map<String, Any>>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) takeShare(intent)
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        takeShare(intent)
    }
    private fun takeShare(i: Intent?) {
        if (i == null || (i.action != Intent.ACTION_SEND && i.action != Intent.ACTION_SEND_MULTIPLE)) return
        val uris = ArrayList<Uri>()
        try {
            if (i.action == Intent.ACTION_SEND) {
                @Suppress("DEPRECATION") (i.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))?.let { uris.add(it) }
            } else {
                @Suppress("DEPRECATION") i.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.addAll(it) }
            }
            val cd = i.clipData
            if (cd != null) for (k in 0 until cd.itemCount) cd.getItemAt(k).uri?.let { if (!uris.contains(it)) uris.add(it) }
        } catch (_: Exception) {}
        i.action = Intent.ACTION_MAIN   // not again when the screen turns
        if (uris.isEmpty()) return
        io.execute {
            val base = File(cacheDir, "shared")
            // old shares (a day and more) go away
            base.listFiles()?.forEach { if (System.currentTimeMillis() - it.lastModified() > 86400000L) it.deleteRecursively() }
            val dir = File(base, System.currentTimeMillis().toString()); dir.mkdirs()
            val out = mutableListOf<Map<String, Any>>()
            for ((n, u) in uris.withIndex()) {
                try {
                    var name = "shared-$n"; var mtime = 0L
                    contentResolver.query(u, null, null, null, null)?.use { c ->
                        if (c.moveToFirst()) {
                            val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME); if (ni >= 0) c.getString(ni)?.let { name = it }
                            for (col in arrayOf("datetaken", "last_modified", "date_modified")) {
                                val ci = c.getColumnIndex(col)
                                if (ci >= 0 && !c.isNull(ci)) { var t = c.getLong(ci); if (col == "date_modified") t *= 1000; if (t > 0) { mtime = t; break } }
                            }
                        }
                    }
                    name = name.replace('/', '-')
                    var f = File(dir, name); var k = 2
                    while (f.exists()) { f = File(dir, "${name.substringBeforeLast('.')} ($k)${if (name.contains('.')) "." + name.substringAfterLast('.') else ""}"); k++ }
                    contentResolver.openInputStream(u)?.use { ins -> f.outputStream().use { ins.copyTo(it, 1 shl 20) } }
                    if (mtime > 0) f.setLastModified(mtime)
                    out.add(mapOf("path" to f.absolutePath, "name" to f.name, "size" to f.length(), "mtime" to (if (mtime > 0) mtime / 1000 else 0L)))
                } catch (_: Exception) {}
            }
            main.post {
                synchronized(shared) { shared.addAll(out) }
                shareCh?.invokeMethod("shared", out.size)
            }
        }
    }

    private var channel: MethodChannel? = null
    private var pickResult: MethodChannel.Result? = null
    private val io = Executors.newSingleThreadExecutor()
    private val thumbs = Executors.newFixedThreadPool(3) // previews for files on a USB drive / the phone
    private val main = Handler(Looper.getMainLooper())
    private val saf = Executors.newFixedThreadPool(4)   // reads of a private USB drive (SafFs)
    private var safResult: MethodChannel.Result? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == 9102) {
            val r = safResult; safResult = null
            val uri = data?.data
            if (resultCode == Activity.RESULT_OK && uri != null) {
                try { contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION) } catch (_: Exception) {}
                val id = SafFs.save(this, uri)
                r?.success(id ?: "sub")   // "sub": a folder inside was picked, not the whole drive
            } else r?.success(null)
            return
        }
        if (requestCode == 9101) {
            val uri = data?.data
            val r = pickResult
            pickResult = null
            if (resultCode == Activity.RESULT_OK && uri != null) {
                try {
                    contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                } catch (_: Exception) {}
                UsbCopy.reset()
                r?.success(mapOf("uri" to uri.toString(), "name" to UsbCopy.name(this, uri)))
            } else r?.success(null)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val sc = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "picloud/share")
        shareCh = sc
        sc.setMethodCallHandler { call, result ->
            if (call.method == "sharedFiles") synchronized(shared) { result.success(ArrayList(shared)); shared.clear() }
            else result.notImplemented()
        }
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "picloud/bg")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    // ---- copy to a USB drive / SD card plugged into the phone ----
                    "usbPick" -> {
                        pickResult = result
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION), 9101)
                    }
                    "usbOk" -> {
                        val u = Uri.parse(call.argument<String>("uri"))
                        io.execute { val ok = UsbCopy.ok(this, u); val n = if (ok) UsbCopy.name(this, u) else ""; main.post { result.success(mapOf("ok" to ok, "name" to n)) } }
                    }
                    "usbStart" -> { UsbCopy.reset(); result.success(true) }
                    "thumb" -> {   // small preview of a photo / video file (Android's own thumbnailer: fast, uses the photo's built-in preview)
                        val path = call.argument<String>("path") ?: ""
                        val sz = call.argument<Int>("size") ?: 256
                        thumbs.execute {
                            val bytes: ByteArray? = try {
                                if (path.startsWith("/saf/")) SafFs.thumb(this, path, sz)
                                else if (Build.VERSION.SDK_INT < 29) null else {
                                    val f = File(path)
                                    val size = android.util.Size(sz, sz)
                                    val video = Regex("\\.(mp4|mov|mkv|m4v|avi|3gp|mts|m2ts|webm|insv)$", RegexOption.IGNORE_CASE).containsMatchIn(path)
                                    // fastest: the small preview cameras store inside the photo (reads only the start of the file)
                                    var quick: ByteArray? = null
                                    if (!video) try {
                                        val ex = android.media.ExifInterface(f.path)
                                        val tb = ex.thumbnailBytes
                                        if (tb != null && tb.size > 2000) {
                                            val rot = when (ex.getAttributeInt(android.media.ExifInterface.TAG_ORIENTATION, 1)) { 6 -> 90f; 3 -> 180f; 8 -> 270f; else -> 0f }
                                            quick = if (rot == 0f) tb else {
                                                val b = android.graphics.BitmapFactory.decodeByteArray(tb, 0, tb.size)
                                                val m = android.graphics.Matrix().apply { postRotate(rot) }
                                                val r = Bitmap.createBitmap(b, 0, 0, b.width, b.height, m, true)
                                                val o = ByteArrayOutputStream(); r.compress(Bitmap.CompressFormat.JPEG, 85, o); b.recycle(); r.recycle(); o.toByteArray()
                                            }
                                        }
                                    } catch (_: Throwable) {}
                                    quick ?: run {
                                        val bmp = if (video) ThumbnailUtils.createVideoThumbnail(f, size, null) else ThumbnailUtils.createImageThumbnail(f, size, null)
                                        val out = ByteArrayOutputStream()
                                        bmp.compress(Bitmap.CompressFormat.JPEG, 82, out)
                                        bmp.recycle()
                                        out.toByteArray()
                                    }
                                }
                            } catch (_: Throwable) { null }
                            main.post { result.success(bytes) }
                        }
                    }
                    "volumes" -> {   // every storage on the phone: internal + plugged USB drives / SD cards (detected automatically)
                        val sm = getSystemService(StorageManager::class.java)
                        val out = ArrayList<Map<String, Any>>()
                        for (v in sm.storageVolumes) {
                            val st = v.state
                            if (st != android.os.Environment.MEDIA_MOUNTED && st != android.os.Environment.MEDIA_MOUNTED_READ_ONLY) continue
                            val dir = if (Build.VERSION.SDK_INT >= 30) v.directory else null
                            var path = dir?.path ?: v.uuid?.let { "/storage/$it" } ?: continue
                            // some phones report a USB drive at its private mount (/mnt/media_rw/ID), which apps can not read;
                            // the readable copy is /storage/ID when Android makes the drive visible to apps
                            if (path.startsWith("/mnt/media_rw/")) {
                                val alt = java.io.File("/storage/" + path.removePrefix("/mnt/media_rw/"))
                                if (alt.isDirectory) path = alt.path
                            }
                            var hidden = path.startsWith("/mnt/media_rw/") || java.io.File(path).list() == null
                            var free = 0L; var total = 0L
                            // allowed once through Android's document access → readable as /saf/ID (see SafFs / safdrive.dart)
                            if (hidden && v.uuid != null && SafFs.tree(this, v.uuid!!) != null) {
                                path = "/saf/" + v.uuid; hidden = false
                                try {
                                    contentResolver.query(DocumentsContract.buildRootsUri("com.android.externalstorage.documents"),
                                        arrayOf(DocumentsContract.Root.COLUMN_ROOT_ID, DocumentsContract.Root.COLUMN_AVAILABLE_BYTES, DocumentsContract.Root.COLUMN_CAPACITY_BYTES), null, null, null)?.use { cu ->
                                        while (cu.moveToNext()) if (cu.getString(0) == v.uuid) { free = cu.getLong(1); total = if (cu.isNull(2)) 0L else cu.getLong(2) }
                                    }
                                } catch (_: Exception) {}
                            }
                            val fs = if (path.startsWith("/saf/")) null else try { StatFs(path) } catch (_: Exception) { null }
                            out.add(mapOf("name" to (v.getDescription(this) ?: "Storage"), "path" to path, "removable" to v.isRemovable,
                                "primary" to v.isPrimary, "free" to (fs?.availableBytes ?: free), "total" to (fs?.totalBytes ?: total),
                                "readOnly" to (st == android.os.Environment.MEDIA_MOUNTED_READ_ONLY),
                                "hidden" to hidden, "uuid" to (v.uuid ?: "")))
                        }
                        result.success(out)
                    }
                    // ---- a USB drive the phone keeps private: allowed once, then read / written through Android's document access ----
                    "safAsk" -> {
                        safResult = result
                        startActivityForResult(SafFs.askIntent(this, call.argument<String>("uuid") ?: "").addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION), 9102)
                    }
                    "safStat", "safList", "safRead", "safMkdirs", "safWrite", "safDelete", "safRename", "safCopyOut" -> {
                        val p = call.argument<String>("path") ?: ""
                        saf.execute {
                            val r: Any? = try {
                                when (call.method) {
                                    "safStat" -> SafFs.stat(this, p)
                                    "safList" -> SafFs.list(this, p)
                                    "safRead" -> SafFs.read(this, p, (call.argument<Number>("offset") ?: 0).toLong(), call.argument<Int>("len") ?: 0)
                                    "safMkdirs" -> SafFs.mkdirs(this, p)
                                    "safWrite" -> SafFs.write(this, p, call.argument<ByteArray>("bytes") ?: ByteArray(0), call.argument<Boolean>("append") ?: false)
                                    "safDelete" -> SafFs.delete(this, p)
                                    "safRename" -> SafFs.rename(this, p, call.argument<String>("name") ?: "")
                                    else -> SafFs.copyOut(this, p, call.argument<String>("dest") ?: "")
                                }
                            } catch (_: Throwable) { null }
                            main.post { result.success(r) }
                        }
                    }
                    "meta" -> {   // camera details of a photo / video on the phone or a USB drive (Info sheet)
                        val path = call.argument<String>("path") ?: ""
                        saf.execute {
                            val out = HashMap<String, Any?>()
                            try {
                                val pfd = if (path.startsWith("/saf/")) SafFs.openPfd(this, path) else android.os.ParcelFileDescriptor.open(File(path), android.os.ParcelFileDescriptor.MODE_READ_ONLY)
                                pfd?.use { fd ->
                                    val ext = path.substringAfterLast('.', "").lowercase()
                                    val video = ext in setOf("mp4", "mov", "m4v", "3gp", "mkv", "insv", "mts", "m2ts", "avi", "webm", "lrf")
                                    if (video) {
                                        val mr = android.media.MediaMetadataRetriever()
                                        try {
                                            mr.setDataSource(fd.fileDescriptor)
                                            fun k(key: Int) = try { mr.extractMetadata(key) } catch (_: Exception) { null }
                                            out["duration"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)
                                            out["width"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                                            out["height"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                                            out["rotation"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                                            out["fps"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_CAPTURE_FRAMERATE)
                                            out["bitrate"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_BITRATE)
                                            out["location"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_LOCATION)
                                            out["date"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_DATE)
                                            out["mime"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_MIMETYPE)
                                            if (Build.VERSION.SDK_INT >= 28) out["frames"] = k(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)
                                        } finally { try { mr.release() } catch (_: Exception) {} }
                                    } else {
                                        val ex = android.media.ExifInterface(fd.fileDescriptor)
                                        for (t in listOf("Make", "Model", "LensMake", "LensModel", "FNumber", "ExposureTime", "ISOSpeedRatings", "PhotographicSensitivity", "FocalLength",
                                                "FocalLengthIn35mmFilm", "ExposureProgram", "ExposureMode", "SceneCaptureType", "WhiteBalance", "Flash", "DateTimeOriginal", "DateTime",
                                                "ImageWidth", "ImageLength", "PixelXDimension", "PixelYDimension", "Software", "DigitalZoomRatio", "ExposureBiasValue", "MeteringMode", "GPSAltitude", "GPSAltitudeRef"))
                                            ex.getAttribute(t)?.let { out[t] = it }
                                        val ll = FloatArray(2)
                                        if (ex.getLatLong(ll)) { out["lat"] = ll[0].toDouble(); out["lon"] = ll[1].toDouble() }
                                    }
                                }
                            } catch (e: Throwable) { out["error"] = e.message }
                            main.post { result.success(out) }
                        }
                    }
                    "mediaScan" -> {   // new photos copied onto the phone: tell the Gallery
                        val paths = call.argument<List<String>>("paths") ?: emptyList()
                        android.media.MediaScannerConnection.scanFile(this, paths.toTypedArray(), null, null)
                        result.success(true)
                    }
                    "openInFiles" -> {   // open a USB drive / card in the phone's own Files app (it can always read it; Share → Pi Cloud from there)
                        val uuid = call.argument<String>("uuid") ?: ""
                        var ok = false
                        if (uuid.isNotEmpty()) try {
                            val root = android.provider.DocumentsContract.buildRootUri("com.android.externalstorage.documents", uuid)
                            startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(root, "vnd.android.document/root").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); ok = true
                        } catch (_: Exception) {}
                        if (!ok) for (pkg in listOf("com.sec.android.app.myfiles", "com.google.android.apps.nbu.files", "com.google.android.documentsui", "com.android.documentsui", "com.mi.android.globalFileexplorer")) {
                            val i = packageManager.getLaunchIntentForPackage(pkg) ?: continue
                            try { startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); ok = true; break } catch (_: Exception) {}
                        }
                        result.success(ok)
                    }
                    "taken" -> {   // when each photo / video was taken (EXIF DateTimeOriginal / video date), 0 if unknown
                        val paths = call.argument<List<String>>("paths") ?: emptyList()
                        Thread {
                            val out = paths.parallelStream().map { p ->
                                if (p.startsWith("/saf/")) SafFs.taken(this, p) else
                                try {
                                    val ext = p.substringAfterLast('.', "").lowercase()
                                    if (ext in setOf("mp4", "mov", "m4v", "3gp", "mkv", "insv", "mts", "m2ts", "avi", "webm")) {
                                        val mr = android.media.MediaMetadataRetriever()
                                        try {
                                            mr.setDataSource(p)
                                            val d = mr.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DATE) ?: ""
                                            val f = java.text.SimpleDateFormat("yyyyMMdd'T'HHmmss", java.util.Locale.US)
                                            f.timeZone = java.util.TimeZone.getTimeZone("UTC")
                                            val t = if (d.length >= 15) f.parse(d.substring(0, 15))?.time ?: 0L else 0L
                                            if (t > 315532800000L) t else 0L   // cameras without a clock write 1904/1970
                                        } finally { try { mr.release() } catch (_: Exception) {} }
                                    } else {
                                        val ex = android.media.ExifInterface(p)
                                        val d = ex.getAttribute(android.media.ExifInterface.TAG_DATETIME_ORIGINAL)
                                            ?: ex.getAttribute(android.media.ExifInterface.TAG_DATETIME) ?: ""
                                        val f = java.text.SimpleDateFormat("yyyy:MM:dd HH:mm:ss", java.util.Locale.US)
                                        val t = if (d.length >= 19) f.parse(d.substring(0, 19))?.time ?: 0L else 0L
                                        if (t > 315532800000L) t else 0L
                                    }
                                } catch (_: Throwable) { 0L }
                            }.collect(java.util.stream.Collectors.toList())   // 2-4 files at once, order kept
                            main.post { result.success(out) }
                        }.start()
                    }
                    "eject" -> {   // make the drive safe to unplug: write everything still in memory out to it (apps can't unmount)
                        val path = call.argument<String>("path")
                        Thread {
                            var ok = true
                            try { Runtime.getRuntime().exec(arrayOf("sync")).waitFor() } catch (_: Exception) {}
                            if (path != null) {
                                try {   // a tiny file written and forced to the disk makes that file system flush too
                                    val f = java.io.File(path, ".picloud-eject")
                                    java.io.FileOutputStream(f).use { o -> o.write(1); o.flush(); o.fd.sync() }
                                    f.delete()
                                } catch (_: Exception) { }
                            }
                            try { Runtime.getRuntime().exec(arrayOf("sync")).waitFor() } catch (_: Exception) { ok = false }
                            main.post { result.success(ok) }
                        }.start()
                    }
                    "storageSettings" -> {   // Android's own storage page, straight in Settings (no "open with" question)
                        val tries = listOf(
                            Intent(Settings.ACTION_INTERNAL_STORAGE_SETTINGS).setPackage("com.android.settings"),
                            Intent(Settings.ACTION_MEMORY_CARD_SETTINGS).setPackage("com.android.settings"),
                            Intent(Settings.ACTION_SETTINGS))
                        var done = false
                        for (i in tries) { if (done) break; try { startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)); done = true } catch (_: Exception) {} }
                        result.success(done)
                    }
                    "usbScan" -> {   // every file in a picked folder / card
                        val u = Uri.parse(call.argument<String>("uri"))
                        io.execute {
                            val r = try { UsbCopy.scan(this, u) } catch (e: Exception) { null }
                            main.post { if (r == null) result.error("scan", "Cannot read that folder (unplugged?)", null) else result.success(r) }
                        }
                    }
                    "usbHas" -> {
                        val u = Uri.parse(call.argument<String>("uri"))
                        val items = call.argument<List<Map<String, Any>>>("items") ?: emptyList()
                        io.execute {
                            val r = items.map { m -> UsbCopy.has(this, u, m["rel"] as String, m["name"] as String, (m["size"] as Number).toLong()) }
                            main.post { result.success(r) }
                        }
                    }
                    "usbDirect" -> {   // can we write straight to the drive (fast)?
                        val u = Uri.parse(call.argument<String>("uri"))
                        io.execute { val d = UsbCopy.isDirect(u); main.post { result.success(d) } }
                    }
                    "usbStop" -> { UsbCopy.stop = true; result.success(true) }
                    "usbCopy" -> {
                        val tree = Uri.parse(call.argument<String>("uri"))
                        val rel = call.argument<String>("rel") ?: ""
                        val name = call.argument<String>("name") ?: "file"
                        val src = Uri.parse(call.argument<String>("src"))
                        val mtime = (call.argument<Number>("mtime") ?: 0).toLong()
                        val size = (call.argument<Number>("size") ?: -1).toLong()
                        io.execute {
                            val r = UsbCopy.copy(this, tree, rel, name, src, mtime, size) { b -> main.post { ch.invokeMethod("usbProgress", b) } }
                            main.post { result.success(r) }
                        }
                    }
                    "start" -> {
                        val i = Intent(this, TransferService::class.java)
                            .putExtra("title", call.argument<String>("title"))
                            .putExtra("text", call.argument<String>("text"))
                        if (Build.VERSION.SDK_INT >= 26) startForegroundService(i) else startService(i)
                        result.success(true)
                    }
                    "update" -> {
                        TransferService.update(this, call.argument<String>("title") ?: "Pi Cloud",
                            call.argument<String>("text") ?: "", call.argument<Int>("progress") ?: -1)
                        result.success(true)
                    }
                    "stop" -> {
                        stopService(Intent(this, TransferService::class.java))
                        val t = call.argument<String>("title")
                        if (!t.isNullOrEmpty()) TransferService.done(this, t, call.argument<String>("text") ?: "")
                        result.success(true)
                    }
                    "notify" -> {   // a plain alert (e.g. "Reel ready")
                        TransferService.done(this, call.argument<String>("title") ?: "Pi Cloud", call.argument<String>("text") ?: "")
                        result.success(true)
                    }
                    "askNotify" -> {
                        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7)
                        result.success(true)
                    }
                    // ---- phone Documents / Download backup: needs "All files access" (Android 11+) ----
                    "filesOk" -> {
                        result.success(if (Build.VERSION.SDK_INT >= 30) android.os.Environment.isExternalStorageManager()
                                       else checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED)
                    }
                    "askFiles" -> {
                        if (Build.VERSION.SDK_INT >= 30) {
                            try { startActivity(Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:$packageName"))) }
                            catch (_: Exception) { startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)) }
                        } else requestPermissions(arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE), 8)
                        result.success(true)
                    }
                    "batteryOk" -> {
                        val pm = getSystemService(POWER_SERVICE) as PowerManager
                        result.success(Build.VERSION.SDK_INT < 23 || pm.isIgnoringBatteryOptimizations(packageName))
                    }
                    "askBattery" -> {
                        if (Build.VERSION.SDK_INT >= 23)
                            startActivity(Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName")))
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("bg", e.message, null) // e.g. Android won't start it from the background: the transfer still runs
            }
        }
    }
}
