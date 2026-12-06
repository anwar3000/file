import 'package:flutter/material.dart';

import 'albums.dart';
import 'theme.dart';

/// The Photos browser (left side on the big screen, "Browse" sheet on the phone):
/// search, then Dates (year → month → day), Places (country → state → town), Taken with (brand → model), Albums.
/// Tap anything → the photos on the right show only that.
class PhotoNav extends ChangeNotifier {
  static final I = PhotoNav();
  /// true while the browser is shown on the left (big screen) — then Photos hides its own "Browse" button
  static final side = ValueNotifier<bool>(false);
  /// photo drives / folders / backup settings changed → Photos reloads
  static final libChanged = ValueNotifier<int>(0);

  Map<String, dynamic> facets = {};
  Map<String, List<String>> aka = {};   // other names of towns (Trivandrum → Thiruvananthapuram)
  List<Map<String, dynamic>> albums = [];
  // kind of pictures (Camera / Screenshots / WhatsApp …) — set by the Photos page
  Map<String, int> cats = {};
  String cat = 'camera';
  void Function(String)? onCat;
  VoidCallback? onFolders;   // "Drives & folders" — which drives / folders are the photo library
  void setCats(Map<String, int> c, String now) { cats = c; cat = now; notifyListeners(); }

  // what is picked
  String year = '', month = '', day = '';      // "2026", "2026-11", "2026-11-29"
  String place = '', placeLabel = '';           // town / state / country name
  String brand = '', device = '';
  String query = '';                            // the panel's own search (filters the lists)

  bool get any => year.isNotEmpty || place.isNotEmpty || brand.isNotEmpty || device.isNotEmpty;

  void setFacets(Map<String, dynamic>? f, Map? a) {
    if (f == null) return;
    facets = f;
    aka = (a ?? const {}).map((k, v) => MapEntry('$k', (v as List).map((e) => '$e').toList()));
    notifyListeners();
  }

  Future<void> loadAlbums() async {
    try { albums = await Albums.list(); notifyListeners(); } catch (_) {}
  }

  void pickDate(String y, [String m = '', String d = '']) {
    final same = year == y && month == m && day == d;
    year = same ? '' : y; month = same ? '' : m; day = same ? '' : d;
    notifyListeners();
  }
  void pickPlace(String p) { place = place == p ? '' : p; placeLabel = place; notifyListeners(); }
  void pickBrand(String b) { final same = brand == b && device.isEmpty; brand = same ? '' : b; device = ''; notifyListeners(); }
  void pickDevice(String b, String d) { final same = device == d; device = same ? '' : d; brand = same ? '' : b; notifyListeners(); }
  void clear() { year = month = day = place = placeLabel = brand = device = ''; notifyListeners(); }
  void setQuery(String q) { if (q == query) return; query = q; notifyListeners(); }

  /// for the media request
  Map<String, String> params() {
    final p = <String, String>{};
    if (year.isNotEmpty) {
      DateTime a, b;
      if (day.isNotEmpty) { a = DateTime.parse(day); b = a.add(const Duration(days: 1)); }
      else if (month.isNotEmpty) { a = DateTime.parse('$month-01'); b = DateTime(a.year, a.month + 1); }
      else { a = DateTime(int.parse(year)); b = DateTime(a.year + 1); }
      p['from'] = '${a.millisecondsSinceEpoch ~/ 1000}';
      p['to'] = '${b.millisecondsSinceEpoch ~/ 1000 - 1}';
    }
    if (place.isNotEmpty) p['place'] = place;
    if (device.isNotEmpty) { p['device'] = device; } else if (brand.isNotEmpty) { p['brand'] = brand; }
    return p;
  }

  /// "Nov 2026 · Thiruvananthapuram · iPhone 13"
  String get label => [
        if (day.isNotEmpty) _dayName(day) else if (month.isNotEmpty) _monthName(month) else if (year.isNotEmpty) year,
        if (place.isNotEmpty) placeLabel,
        if (device.isNotEmpty) device else if (brand.isNotEmpty) brand,
      ].join(' · ');
}

/// PHP sends an empty list [] instead of {} when there is nothing
Map<String, dynamic> _m(Object? x) => x is Map ? x.map((k, v) => MapEntry('$k', v)) : <String, dynamic>{};

const _mn = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
String _monthName(String ym) => '${_mn[int.parse(ym.substring(5, 7)) - 1]} ${ym.substring(0, 4)}';
String _dayName(String d) => '${int.parse(d.substring(8))} ${_mn[int.parse(d.substring(5, 7)) - 1].substring(0, 3)} ${d.substring(0, 4)}';

class PhotoNavPanel extends StatefulWidget {
  /// big screen: a row on top to switch to the other tabs / open the full menu
  final Widget? top;
  final VoidCallback? onPicked;   // phone sheet: close after a pick
  const PhotoNavPanel({super.key, this.top, this.onPicked});
  @override
  State<PhotoNavPanel> createState() => _PhotoNavPanelState();
}

class _PhotoNavPanelState extends State<PhotoNavPanel> {
  final q = TextEditingController(text: PhotoNav.I.query);
  final open = <String>{};

  @override
  void initState() {
    super.initState();
    if (PhotoNav.I.albums.isEmpty) PhotoNav.I.loadAlbums();
    PhotoNav.I.addListener(_sync);
  }
  @override
  void dispose() { PhotoNav.I.removeListener(_sync); super.dispose(); }
  // typed in the Photos search at the top → the same words here
  void _sync() { if (q.text != PhotoNav.I.query) q.text = PhotoNav.I.query; }

  bool _hit(String s, [List<String> also = const []]) {
    final w = PhotoNav.I.query.trim().toLowerCase();
    if (w.isEmpty) return true;
    return s.toLowerCase().contains(w) || also.any((a) => a.toLowerCase().contains(w));
  }

  void _picked() => widget.onPicked?.call();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: PhotoNav.I,
        builder: (context, _) {
          final n = PhotoNav.I;
          final cs = Theme.of(context).colorScheme;
          final searching = n.query.trim().isNotEmpty;
          final years = _m(n.facets['years']);
          final places = _m(n.facets['places']);
          final devices = _m(n.facets['devices']);

          Widget head(String t, IconData ic) => Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
                child: Row(children: [Icon(ic, size: 16, color: cs.onSurfaceVariant), const SizedBox(width: 6), Text(t, style: TextStyle(fontWeight: FontWeight.w800, color: cs.onSurfaceVariant, fontSize: 12.5))]),
              );
          Widget item(String label, int count, bool on, VoidCallback tap, {int level = 0, String? id, bool canOpen = false, IconData? icon, String? sub}) {
            final isOpen = id != null && (open.contains(id) || searching);
            // every line is a button: tap the name to show those photos, tap the round arrow to open what is inside
            return Padding(
              padding: EdgeInsets.fromLTRB(6.0 + level * 14, 2, 6, 2),
              child: Material(
                color: on ? Brand.gold.withOpacity(.22) : cs.surfaceContainerHighest.withOpacity(level == 0 ? .55 : .3),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: on ? const BorderSide(color: Brand.gold, width: 1.5) : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
              onTap: () { tap(); _picked(); },
              child: Container(
                constraints: const BoxConstraints(minHeight: 46),
                padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
                child: Row(children: [
                  if (canOpen)
                    Material(
                      color: isOpen ? Brand.gold.withOpacity(.25) : cs.onSurface.withOpacity(.08),
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => setState(() => open.contains(id) ? open.remove(id) : open.add(id!)),
                        child: SizedBox(
                          width: 36, height: 36,
                          child: Icon(isOpen ? Icons.expand_more_rounded : Icons.chevron_right_rounded, size: 26, color: isOpen ? Brand.gold : cs.onSurface),
                        ),
                      ),
                    )
                  else
                    const SizedBox(width: 36),
                  if (icon != null) ...[const SizedBox(width: 2), Icon(icon, size: 16, color: cs.onSurfaceVariant)],
                  const SizedBox(width: 6),
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: on ? FontWeight.w700 : FontWeight.w500, fontSize: 13.5)),
                    if (sub != null) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                  ])),
                  Text('$count', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                ]),
              ),
                ),
              ),
            );
          }

          final rows = <Widget>[];
          // ---- kind of pictures
          const kinds = [
            ('camera', Icons.photo_camera_rounded, 'Camera'),
            ('screenshot', Icons.screenshot_rounded, 'Screenshots'),
            ('received', Icons.forum_rounded, 'WhatsApp & apps'),
            ('other', Icons.image_rounded, 'Other'),
            ('', Icons.apps_rounded, 'Everything'),
          ];
          final kl = [
            for (final (k, ic, t) in kinds)
              if ((k == '' || (n.cats[k] ?? 0) > 0 || n.cat == k) && _hit(t))
                item(t, k == '' ? n.cats.values.fold<int>(0, (a, b) => a + b) : (n.cats[k] ?? 0), n.cat == k, () => n.onCat?.call(k), icon: ic),
          ];
          if (n.onCat != null && kl.isNotEmpty) { rows.add(head('Show', Icons.filter_alt_rounded)); rows.addAll(kl); }
          // ---- places: country → state → town (a search shows every match, e.g. "trivandrum" or "azerbaijan")
          final pl = <Widget>[];
          for (final ce in places.entries) {
            final c = ce.value as Map; final states = _m(c['s']);
            final townNames = [for (final st in states.values) ..._m((st as Map)['t']).keys.map((e) => '$e')];
            final cHit = _hit(ce.key);
            final anyBelow = states.keys.any((s) => _hit(s)) || townNames.any((t) => _hit(t, n.aka[t] ?? const []));
            if (!cHit && !anyBelow) continue;
            final cid = 'c:${ce.key}';
            pl.add(item(ce.key, (c['n'] as num).toInt(), n.place == ce.key, () => n.pickPlace(ce.key), id: cid, canOpen: states.isNotEmpty, icon: Icons.public_rounded));
            if (open.contains(cid) || searching) {
              for (final se in states.entries) {
                final s = se.value as Map; final towns = _m(s['t']);
                final sHit = cHit || _hit(se.key) || towns.keys.any((t) => _hit(t, n.aka[t] ?? const []));
                if (searching && !sHit) continue;
                final sid = 's:${ce.key}/${se.key}';
                final oneTown = towns.length == 1 && towns.keys.first == se.key;
                pl.add(item(se.key, (s['n'] as num).toInt(), n.place == se.key, () => n.pickPlace(se.key), level: 1, id: sid, canOpen: towns.isNotEmpty && !oneTown));
                if (!oneTown && (open.contains(sid) || searching)) {
                  for (final te in towns.entries) {
                    final aka = n.aka[te.key] ?? const <String>[];
                    if (searching && !cHit && !_hit(se.key) && !_hit(te.key, aka)) continue;
                    final w = n.query.trim().toLowerCase();
                    final viaAll = w.isEmpty || te.key.toLowerCase().contains(w) ? const <String>[] : aka.where((a) => a.toLowerCase().contains(w)).toList();
                    final via = viaAll.isEmpty ? null : viaAll.first;
                    pl.add(item(te.key, (te.value as num).toInt(), n.place == te.key, () => n.pickPlace(te.key), level: 2, icon: Icons.place_outlined, sub: via == null ? null : 'also called $via'));
                  }
                }
              }
            }
          }
          if (pl.isNotEmpty) { rows.add(head('Places', Icons.place_rounded)); rows.addAll(pl); }

          // ---- dates: year → month → day
          const mShort = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
          final dl = <Widget>[];
          for (final ye in years.entries) {
            final y = ye.value as Map; final months = _m(y['m']);
            String mName(String k) => _mn[int.parse(k.substring(5, 7)) - 1];
            final yHit = _hit(ye.key);
            final mHits = months.keys.where((k) => _hit(mName(k)) || _hit(mShort[int.parse(k.substring(5, 7)) - 1]) || _hit(k)).toList();
            if (!yHit && mHits.isEmpty) continue;
            final yid = 'y:${ye.key}';
            dl.add(item(ye.key, (y['n'] as num).toInt(), n.year == ye.key && n.month.isEmpty, () => n.pickDate(ye.key), id: yid, canOpen: true, icon: Icons.calendar_today_rounded));
            if (open.contains(yid) || searching) {
              for (final me in months.entries) {
                if (searching && !yHit && !mHits.contains(me.key)) continue;
                final m = me.value as Map; final days = _m(m['d']);
                final mid = 'm:${me.key}';
                dl.add(item(mName(me.key), (m['n'] as num).toInt(), n.month == me.key && n.day.isEmpty, () => n.pickDate(ye.key, me.key), level: 1, id: mid, canOpen: days.length > 1));
                if (open.contains(mid)) {
                  for (final de in days.entries) {
                    final d = DateTime.parse(de.key);
                    const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
                    dl.add(item('${d.day} ${mName(me.key).substring(0, 3)} · ${wd[d.weekday - 1]}', (de.value as num).toInt(), n.day == de.key, () => n.pickDate(ye.key, me.key, de.key), level: 2));
                  }
                }
              }
            }
          }
          if (dl.isNotEmpty) { rows.add(head('Dates', Icons.event_rounded)); rows.addAll(dl); }

          // ---- taken with: brand → model (iPhone → iPhone 11, 13, 16)
          final vl = <Widget>[];
          for (final be in devices.entries) {
            final b = be.value as Map; final models = _m(b['m']);
            final bHit = _hit(be.key); final mHits = models.keys.where((m) => _hit(m)).toList();
            if (!bHit && mHits.isEmpty) continue;
            final bid = 'b:${be.key}';
            final single = models.length == 1 && models.keys.first == be.key;
            vl.add(item(be.key, (b['n'] as num).toInt(), n.brand == be.key && n.device.isEmpty, () => n.pickBrand(be.key), id: bid, canOpen: !single,
                icon: be.key == 'DJI' || be.key == 'Insta360' || be.key == 'GoPro' ? Icons.videocam_rounded : be.key == 'Unknown' ? Icons.help_outline_rounded : Icons.smartphone_rounded));
            if (!single && (open.contains(bid) || searching)) {
              for (final me in models.entries) {
                if (searching && !bHit && !mHits.contains(me.key)) continue;
                vl.add(item(me.key, (me.value as num).toInt(), n.device == me.key, () => n.pickDevice(be.key, me.key), level: 1));
              }
            }
          }
          if (vl.isNotEmpty) { rows.add(head('Taken with', Icons.photo_camera_rounded)); rows.addAll(vl); }

          // ---- albums
          final al = [for (final a in n.albums) if (_hit('${a['name']}')) a];
          if (al.isNotEmpty) {
            rows.add(head('Albums', Icons.photo_album_rounded));
            for (final a in al.take(searching ? 40 : 25)) {
              rows.add(item('${a['name']}', ((a['count'] ?? 0) as num).toInt(), false, () {
                Navigator.push(context, MaterialPageRoute(builder: (_) => AlbumScreen(id: '${a['id']}', name: '${a['name']}')));
              }, icon: Icons.photo_album_outlined));
            }
          }

          return Column(children: [
            if (widget.top != null) widget.top!,
            if (n.onFolders != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () { _picked(); n.onFolders!(); },
                    icon: const Icon(Icons.settings_rounded, size: 18),
                    label: const Text('Photo settings · drives & backup'),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
              child: TextField(
                controller: q,
                onChanged: n.setQuery,
                decoration: InputDecoration(
                  hintText: 'Search places, dates, phones, albums',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: q.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () { q.clear(); n.setQuery(''); }),
                  isDense: true, filled: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                ),
              ),
            ),
            if (n.any)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
                child: Row(children: [
                  Expanded(child: Text('Showing: ${n.label}', maxLines: 2, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
                  TextButton(onPressed: () { n.clear(); _picked(); }, child: const Text('Show all')),
                ]),
              ),
            Expanded(
              child: rows.isEmpty
                  ? Padding(padding: const EdgeInsets.all(20), child: Text(n.facets.isEmpty ? 'Loading…' : 'Nothing matches “${n.query}”', style: TextStyle(color: cs.onSurfaceVariant)))
                  : ListView(padding: const EdgeInsets.only(bottom: 20), children: rows),
            ),
          ]);
        },
      );
}

/// phone: the same browser as a sheet
Future<void> showPhotoNav(BuildContext context) => showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SizedBox(height: MediaQuery.of(c).size.height * .85, child: PhotoNavPanel(onPicked: () => Navigator.of(c).maybePop())),
    );
