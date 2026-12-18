import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ===== IR service =====
class IrService {
  static const _ch = MethodChannel('home_remote/ir');

  static Future<bool> hasEmitter() async {
    try {
      return await _ch.invokeMethod<bool>('hasEmitter') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> transmit(int freq, List<int> pattern) async {
    try {
      return await _ch.invokeMethod<bool>(
              'transmit', {'freq': freq, 'pattern': pattern}) ??
          false;
    } catch (_) {
      return false;
    }
  }
}

// ===== IR codes =====
class IrFrame {
  final int freq;
  final List<int> pattern;
  const IrFrame(this.freq, this.pattern);
}

enum IrProto { nec, samsung32, sirc12 }

class IrProfile {
  final String id;
  final String name;
  final IrProto proto;
  final int address;
  final Map<String, int> codes;
  const IrProfile(this.id, this.name, this.proto, this.address, this.codes);

  IrFrame? frame(String key) {
    final c = codes[key];
    if (c == null) return null;
    switch (proto) {
      case IrProto.nec:
        return IrFrame(38000, _nec(address, c, invertAddress: true));
      case IrProto.samsung32:
        return IrFrame(38000, _nec(address, c, invertAddress: false));
      case IrProto.sirc12:
        return IrFrame(40000, _sirc12(address, c));
    }
  }
}

List<int> _nec(int addr, int cmd, {required bool invertAddress}) {
  final b1 = invertAddress ? (~addr & 0xFF) : addr;
  final word = (addr & 0xFF) | (b1 << 8) | ((cmd & 0xFF) << 16) | ((~cmd & 0xFF) << 24);
  final p = <int>[9000, 4500];
  for (var i = 0; i < 32; i++) {
    p.add(560);
    p.add(((word >> i) & 1) == 1 ? 1690 : 560);
  }
  p.add(560);
  return p;
}

List<int> _sirc12(int addr, int cmd) {
  final p = <int>[2400, 600];
  final bits = (cmd & 0x7F) | ((addr & 0x1F) << 7);
  for (var i = 0; i < 12; i++) {
    p.add(((bits >> i) & 1) == 1 ? 1200 : 600);
    p.add(600);
  }
  return p;
}

const profiles = <IrProfile>[
  IrProfile('samsung_tv', 'Samsung TV', IrProto.samsung32, 0x07, {
    'power': 0x02, 'mute': 0x0F, 'volUp': 0x07, 'volDown': 0x0B,
    'chUp': 0x12, 'chDown': 0x10, 'up': 0x60, 'down': 0x61,
    'left': 0x65, 'right': 0x62, 'ok': 0x68, 'back': 0x58,
    'home': 0x79, 'menu': 0x1A, 'input': 0x01,
  }),
  IrProfile('lg_tv', 'LG TV', IrProto.nec, 0x04, {
    'power': 0x08, 'mute': 0x09, 'volUp': 0x02, 'volDown': 0x03,
    'chUp': 0x00, 'chDown': 0x01, 'up': 0x40, 'down': 0x41,
    'left': 0x07, 'right': 0x06, 'ok': 0x44, 'back': 0x28,
    'home': 0x7C, 'menu': 0x43, 'input': 0x0B,
  }),
  IrProfile('sony_tv', 'Sony TV', IrProto.sirc12, 0x01, {
    'power': 21, 'mute': 20, 'volUp': 18, 'volDown': 19,
    'chUp': 16, 'chDown': 17, 'up': 116, 'down': 117,
    'left': 52, 'right': 51, 'ok': 101, 'home': 96, 'input': 37,
  }),
  IrProfile('custom', 'Custom IR', IrProto.nec, 0, {}),
];

IrProfile profileById(String id) =>
    profiles.firstWhere((p) => p.id == id, orElse: () => profiles.first);

IrFrame? necFrame(int? addr, int? cmd) {
  if (addr == null || cmd == null || addr < 0 || addr > 255 || cmd < 0 || cmd > 255) return null;
  return IrFrame(38000, _nec(addr, cmd, invertAddress: true));
}

IrFrame? parsePronto(String text) {
  try {
    final w = text
        .trim()
        .split(RegExp(r'[\s,]+'))
        .where((e) => e.isNotEmpty)
        .map((e) => int.parse(e, radix: 16))
        .toList();
    if (w.length < 6 || w[0] != 0) return null;
    final unit = w[1] * 0.241246;
    if (unit <= 0) return null;
    final n1 = w[2], n2 = w[3];
    final pairs = n1 > 0 ? n1 : n2;
    final start = 4 + (n1 > 0 ? 0 : n1 * 2);
    if (w.length < start + pairs * 2) return null;
    final out = <int>[];
    for (var i = 0; i < pairs * 2; i++) {
      out.add((w[start + i] * unit).round());
    }
    return IrFrame((1000000 / unit).round(), out);
  } catch (_) {
    return null;
  }
}

class CustomBtn {
  String label, type, a, b;
  CustomBtn(this.label, this.type, this.a, [this.b = '']);
  IrFrame? frame() => type == 'pronto'
      ? parsePronto(a)
      : necFrame(int.tryParse(a.trim(), radix: 16), int.tryParse(b.trim(), radix: 16));
  Map<String, dynamic> toJson() => {'label': label, 'type': type, 'a': a, 'b': b};
  factory CustomBtn.fromJson(Map<String, dynamic> j) =>
      CustomBtn(j['label'], j['type'], j['a'], j['b'] ?? '');
}

// ===== Strings (Arabic / English) =====
const strings = <String, Map<String, String>>{
  'ar': {
    'app': 'ريموت المنزل', 'devices': 'الأجهزة', 'remote': 'الريموت', 'settings': 'الإعدادات',
    'add': 'إضافة جهاز', 'name': 'اسم الجهاز', 'brand': 'الشركة والنوع', 'model': 'الطراز',
    'version': 'إصدار النظام', 'save': 'حفظ', 'cancel': 'إلغاء', 'delete': 'حذف الجهاز',
    'none': 'لا توجد أجهزة. أضف جهازاً أولاً.', 'pick': 'اختر جهازاً من القائمة',
    'noIr': 'هذا الهاتف لا يملك مرسل أشعة تحت الحمراء (IR).',
    'noCode': 'هذا الزر غير متوفر لهذا الجهاز.', 'sent': 'أُرسل',
    'bg': 'الخلفية', 'dim': 'تعتيم الخلفية', 'iconSize': 'حجم أيقونات الأجهزة',
    'btnSize': 'حجم أزرار الريموت', 'shape': 'الشكل', 'round': 'مستدير', 'circle': 'دائري',
    'square': 'مربع', 'accent': 'لون التمييز', 'showVer': 'إظهار الطراز والإصدار',
    'lang': 'اللغة', 'reset': 'استعادة الافتراضي', 'back': 'رجوع', 'home': 'الرئيسية',
    'menu': 'القائمة', 'input': 'المصدر', 'ok': 'موافق', 'vol': 'الصوت', 'ch': 'القناة',
    'irNote': 'التحكم يتم عبر مرسل IR في الهاتف. الأكواد المضمّنة عامة وقد تختلف بين الطرازات.',
    'ha': 'Home Assistant (أجهزة Wi-Fi / Zigbee / Bluetooth)', 'haUrl': 'عنوان الخادم', 'haToken': 'رمز الوصول الطويل',
    'connect': 'اتصال وتحديث', 'haOk': 'متصل: %n جهاز', 'haFail': 'فشل الاتصال', 'on': 'تشغيل', 'off': 'إيقاف',
    'open': 'فتح', 'close': 'إغلاق', 'stop': 'توقف', 'lock': 'قفل', 'unlock': 'فتح القفل', 'start': 'ابدأ',
    'pause': 'إيقاف مؤقت', 'dock': 'العودة للقاعدة', 'bri': 'السطوع',
    'haHelp': 'أنشئ الرمز من ملفك الشخصي في Home Assistant. استخدم عنوان الشبكة المحلية مثل http://192.168.1.10:8123',
    'addBtn': 'إضافة زر IR', 'label': 'اسم الزر', 'pronto': 'كود Pronto', 'nec': 'كود NEC', 'code': 'كود Pronto (hex)',
    'addr': 'العنوان (hex)', 'cmd': 'الأمر (hex)', 'badCode': 'الكود غير صالح.',
    'customHelp': 'أضف أي زر IR لأي جهاز (مكيّف، مروحة، سماعة، ريسيفر) بكود Pronto أو NEC. اضغط مطولاً على الزر لحذفه.',
  },
  'en': {
    'app': 'Home Remote', 'devices': 'Devices', 'remote': 'Remote', 'settings': 'Settings',
    'add': 'Add device', 'name': 'Device name', 'brand': 'Brand and type', 'model': 'Model',
    'version': 'System version', 'save': 'Save', 'cancel': 'Cancel', 'delete': 'Delete device',
    'none': 'No devices yet. Add one first.', 'pick': 'Pick a device from the list',
    'noIr': 'This phone has no infrared (IR) emitter.',
    'noCode': 'This button is not available for this device.', 'sent': 'Sent',
    'bg': 'Background', 'dim': 'Background dimming', 'iconSize': 'Device icon size',
    'btnSize': 'Remote button size', 'shape': 'Shape', 'round': 'Rounded', 'circle': 'Circle',
    'square': 'Square', 'accent': 'Accent color', 'showVer': 'Show model and version',
    'lang': 'Language', 'reset': 'Reset to defaults', 'back': 'Back', 'home': 'Home',
    'menu': 'Menu', 'input': 'Input', 'ok': 'OK', 'vol': 'Volume', 'ch': 'Channel',
    'irNote': 'Control goes through the phone\'s IR blaster. Built-in codes are the common ones and may differ between models.',
    'ha': 'Home Assistant (Wi-Fi / Zigbee / Bluetooth devices)', 'haUrl': 'Server address', 'haToken': 'Long-lived access token',
    'connect': 'Connect and refresh', 'haOk': 'Connected: %n devices', 'haFail': 'Connection failed', 'on': 'On', 'off': 'Off',
    'open': 'Open', 'close': 'Close', 'stop': 'Stop', 'lock': 'Lock', 'unlock': 'Unlock', 'start': 'Start',
    'pause': 'Pause', 'dock': 'Return to dock', 'bri': 'Brightness',
    'haHelp': 'Create the token in your Home Assistant profile. Use a local address such as http://192.168.1.10:8123',
    'addBtn': 'Add IR button', 'label': 'Button name', 'pronto': 'Pronto code', 'nec': 'NEC code', 'code': 'Pronto code (hex)',
    'addr': 'Address (hex)', 'cmd': 'Command (hex)', 'badCode': 'The code is not valid.',
    'customHelp': 'Add any IR button for any device (AC, fan, speaker, receiver) using a Pronto or NEC code. Long-press a button to delete it.',
  },
};

// ===== Home Assistant =====
const haDomains = ['light', 'switch', 'fan', 'cover', 'lock', 'climate', 'media_player', 'vacuum'];

IconData haIcon(String d) => const {
      'light': Icons.lightbulb_outline,
      'switch': Icons.power,
      'fan': Icons.air,
      'cover': Icons.blinds,
      'lock': Icons.lock_outline,
      'climate': Icons.ac_unit,
      'media_player': Icons.speaker,
      'vacuum': Icons.cleaning_services,
    }[d] ??
    Icons.devices_other;

class HaEntity {
  final String id, name, domain;
  String state;
  Map<String, dynamic> attrs;
  HaEntity(this.id, this.name, this.domain, this.state, this.attrs);
  factory HaEntity.fromJson(Map<String, dynamic> j) {
    final id = j['entity_id'] as String;
    final a = Map<String, dynamic>.from(j['attributes'] ?? {});
    return HaEntity(id, (a['friendly_name'] ?? id).toString(), id.split('.').first,
        j['state'].toString(), a);
  }
}

class HaClient {
  final String url, token;
  HaClient(this.url, this.token);

  Uri _u(String p) => Uri.parse(url.trim().replaceAll(RegExp(r'/+$'), '') + p);

  Future<dynamic> _req(String m, String p, [Object? body]) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final r = await c.openUrl(m, _u(p));
      r.headers.set('Authorization', 'Bearer ${token.trim()}');
      r.headers.contentType = ContentType.json;
      if (body != null) r.write(jsonEncode(body));
      final res = await r.close().timeout(const Duration(seconds: 10));
      final txt = await res.transform(utf8.decoder).join();
      if (res.statusCode >= 300) throw HttpException('HTTP ${res.statusCode}');
      return txt.isEmpty ? null : jsonDecode(txt);
    } finally {
      c.close();
    }
  }

  Future<List<HaEntity>> states() async {
    final l = await _req('GET', '/api/states') as List;
    final out = l
        .map((e) => HaEntity.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => haDomains.contains(e.domain))
        .toList();
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  Future<HaEntity> state(String id) async =>
      HaEntity.fromJson(Map<String, dynamic>.from(await _req('GET', '/api/states/$id')));

  Future<void> call(String domain, String service, Map<String, dynamic> data) =>
      _req('POST', '/api/services/$domain/$service', data);
}

class HaControls extends StatefulWidget {
  final HaClient client;
  final HaEntity entity;
  final String Function(String) t;
  const HaControls({super.key, required this.client, required this.entity, required this.t});
  @override
  State<HaControls> createState() => _HaControlsState();
}

class _HaControlsState extends State<HaControls> {
  late HaEntity e = widget.entity;
  String? err;

  Future<void> svc(String service, [Map<String, dynamic> extra = const {}]) async {
    try {
      await widget.client.call(e.domain, service, {'entity_id': e.id, ...extra});
      await Future.delayed(const Duration(milliseconds: 400));
      final n = await widget.client.state(e.id);
      e.state = n.state;
      e.attrs = n.attrs;
      err = null;
    } catch (x) {
      err = x.toString();
    }
    if (mounted) setState(() {});
  }

  double _num(String k, double d) => (e.attrs[k] is num) ? (e.attrs[k] as num).toDouble() : d;

  Widget btn(String label, VoidCallback f, {IconData? icon}) => FilledButton.tonalIcon(
        onPressed: f,
        icon: icon == null ? const SizedBox.shrink() : Icon(icon),
        label: Text(label),
      );

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    final on = e.state == 'on' || e.state == 'open' || e.state == 'unlocked' || e.state == 'playing' || e.state == 'cleaning' || ['heat', 'cool', 'auto', 'heat_cool', 'dry', 'fan_only'].contains(e.state);
    final rows = <Widget>[];
    switch (e.domain) {
      case 'light':
        rows.add(Wrap(spacing: 8, children: [btn(t('on'), () => svc('turn_on')), btn(t('off'), () => svc('turn_off'))]));
        final pct = (_num('brightness', 0) / 255 * 100).clamp(1, 100).toDouble();
        rows.add(Text(t('bri')));
        rows.add(Slider(value: pct, min: 1, max: 100, onChanged: (v) => setState(() => e.attrs['brightness'] = v * 2.55), onChangeEnd: (v) => svc('turn_on', {'brightness_pct': v.round()})));
        break;
      case 'fan':
        rows.add(Wrap(spacing: 8, children: [btn(t('on'), () => svc('turn_on')), btn(t('off'), () => svc('turn_off'))]));
        rows.add(Slider(value: _num('percentage', 0).clamp(0, 100).toDouble(), max: 100, onChanged: (v) => setState(() => e.attrs['percentage'] = v), onChangeEnd: (v) => svc('set_percentage', {'percentage': v.round()})));
        break;
      case 'switch':
        rows.add(Wrap(spacing: 8, children: [btn(t('on'), () => svc('turn_on')), btn(t('off'), () => svc('turn_off'))]));
        break;
      case 'cover':
        rows.add(Wrap(spacing: 8, children: [btn(t('open'), () => svc('open_cover')), btn(t('stop'), () => svc('stop_cover')), btn(t('close'), () => svc('close_cover'))]));
        if (e.attrs['current_position'] != null) {
          rows.add(Slider(value: _num('current_position', 0).clamp(0, 100).toDouble(), max: 100, onChanged: (v) => setState(() => e.attrs['current_position'] = v), onChangeEnd: (v) => svc('set_cover_position', {'position': v.round()})));
        }
        break;
      case 'lock':
        rows.add(Wrap(spacing: 8, children: [btn(t('lock'), () => svc('lock'), icon: Icons.lock), btn(t('unlock'), () => svc('unlock'), icon: Icons.lock_open)]));
        break;
      case 'climate':
        final tgt = _num('temperature', 24);
        rows.add(Wrap(spacing: 8, children: [btn(t('on'), () => svc('turn_on')), btn(t('off'), () => svc('turn_off'))]));
        rows.add(Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton.filledTonal(onPressed: () => svc('set_temperature', {'temperature': tgt - 1}), icon: const Icon(Icons.remove)),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 18), child: Text('${tgt.toStringAsFixed(tgt % 1 == 0 ? 0 : 1)}°', style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800))),
          IconButton.filledTonal(onPressed: () => svc('set_temperature', {'temperature': tgt + 1}), icon: const Icon(Icons.add)),
        ]));
        break;
      case 'media_player':
        rows.add(Wrap(spacing: 8, children: [
          IconButton.filledTonal(onPressed: () => svc('media_previous_track'), icon: const Icon(Icons.skip_previous)),
          IconButton.filled(onPressed: () => svc('media_play_pause'), icon: const Icon(Icons.play_arrow)),
          IconButton.filledTonal(onPressed: () => svc('media_next_track'), icon: const Icon(Icons.skip_next)),
          btn(t('on'), () => svc('turn_on')), btn(t('off'), () => svc('turn_off')),
        ]));
        rows.add(Slider(value: _num('volume_level', 0).clamp(0, 1).toDouble(), onChanged: (v) => setState(() => e.attrs['volume_level'] = v), onChangeEnd: (v) => svc('volume_set', {'volume_level': v})));
        break;
      case 'vacuum':
        rows.add(Wrap(spacing: 8, children: [btn(t('start'), () => svc('start')), btn(t('pause'), () => svc('pause')), btn(t('dock'), () => svc('return_to_base'))]));
        break;
    }
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(haIcon(e.domain), color: on ? Colors.greenAccent : null),
          const SizedBox(width: 10),
          Expanded(child: Text(e.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          Text(e.state, style: const TextStyle(color: Colors.white70)),
        ]),
        Text(e.id, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12, color: Colors.white54)),
        const SizedBox(height: 12),
        ...rows,
        if (err != null) Text(err!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
      ]),
    );
  }
}

// ===== App state =====
const bgGradients = <List<Color>>[
  [Color(0xFF0D1B3D), Color(0xFF7B5CFF), Color(0xFF00D4C8)],
  [Color(0xFF16102E), Color(0xFF3B1255), Color(0xFFFF4F7B)],
  [Color(0xFF031225), Color(0xFF06243F), Color(0xFF25C9F0)],
  [Color(0xFF06150F), Color(0xFF0B2A22), Color(0xFF11998E)],
  [Color(0xFF04060D), Color(0xFF0B0F1E), Color(0xFF33406B)],
  [Color(0xFF1C0B2B), Color(0xFF3A1038), Color(0xFFC084FC)],
];
const accents = <Color>[
  Color(0xFF4FD1C5), Color(0xFFF6AD55), Color(0xFFF687B3),
  Color(0xFF90CDF4), Color(0xFFB794F4), Color(0xFF9AE6B4),
];

class Dev {
  String id, name, profile, model, ver;
  List<CustomBtn> custom;
  Dev(this.id, this.name, this.profile, this.model, this.ver, [List<CustomBtn>? c])
      : custom = c ?? [];
  Map<String, dynamic> toJson() => {
        'id': id, 'name': name, 'profile': profile, 'model': model, 'ver': ver,
        'custom': custom.map((e) => e.toJson()).toList(),
      };
  factory Dev.fromJson(Map<String, dynamic> j) => Dev(
        j['id'], j['name'], j['profile'], j['model'] ?? '', j['ver'] ?? '',
        ((j['custom'] ?? []) as List).map((e) => CustomBtn.fromJson(Map<String, dynamic>.from(e))).toList(),
      );
}

class AppState extends ChangeNotifier {
  String lang = 'ar', shape = 'round';
  int bg = 0, accent = 0;
  double dim = .35, icon = 72, btn = 60;
  bool showVer = true;
  String? sel;
  String haUrl = '', haToken = '', haMsg = '';
  List<HaEntity> haEntities = [];
  HaClient? get ha => haUrl.trim().isEmpty || haToken.trim().isEmpty ? null : HaClient(haUrl, haToken);

  Future<void> refreshHa() async {
    final c = ha;
    if (c == null) return;
    try {
      haEntities = await c.states();
      haMsg = t('haOk').replaceAll('%n', '${haEntities.length}');
    } catch (x) {
      haMsg = '${t('haFail')}: $x';
    }
    notifyListeners();
  }

  List<Dev> devs = [
    Dev('1', 'Samsung TV', 'samsung_tv', 'QN90C 65"', 'Tizen 7.0'),
    Dev('2', 'LG TV', 'lg_tv', 'OLED C3', 'webOS 23'),
    Dev('3', 'Sony TV', 'sony_tv', 'KD-55X80J', 'Google TV 12'),
  ];

  String t(String k) => strings[lang]![k] ?? k;
  Color get accentColor => accents[accent];
  double radius(double size) =>
      shape == 'circle' ? size / 2 : shape == 'square' ? 8 : size * .26;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('state');
    if (raw == null) return;
    final j = jsonDecode(raw) as Map<String, dynamic>;
    lang = j['lang'] ?? lang;
    shape = j['shape'] ?? shape;
    bg = j['bg'] ?? bg;
    accent = j['accent'] ?? accent;
    dim = (j['dim'] ?? dim).toDouble();
    icon = (j['icon'] ?? icon).toDouble();
    btn = (j['btn'] ?? btn).toDouble();
    showVer = j['showVer'] ?? showVer;
    sel = j['sel'];
    haUrl = j['haUrl'] ?? '';
    haToken = j['haToken'] ?? '';
    if (j['devs'] != null) {
      devs = (j['devs'] as List).map((e) => Dev.fromJson(e)).toList();
    }
    notifyListeners();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'state',
        jsonEncode({
          'lang': lang, 'shape': shape, 'bg': bg, 'accent': accent, 'dim': dim,
          'icon': icon, 'btn': btn, 'showVer': showVer, 'sel': sel, 'haUrl': haUrl, 'haToken': haToken,
          'devs': devs.map((d) => d.toJson()).toList(),
        }));
  }

  void change(void Function() f) {
    f();
    notifyListeners();
    _save();
  }
}

final app = AppState();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await app.load();
  app.refreshHa();
  runApp(const HomeRemoteApp());
}

class HomeRemoteApp extends StatelessWidget {
  const HomeRemoteApp({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app,
        builder: (_, __) => MaterialApp(
          title: app.t('app'),
          debugShowCheckedModeBanner: false,
          locale: Locale(app.lang),
          theme: ThemeData(
            brightness: Brightness.dark,
            colorScheme: ColorScheme.fromSeed(
                seedColor: app.accentColor, brightness: Brightness.dark),
            useMaterial3: true,
          ),
          builder: (c, child) => Directionality(
            textDirection:
                app.lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
            child: child!,
          ),
          home: const Shell(),
        ),
      );
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int tab = 0;
  @override
  Widget build(BuildContext context) {
    final g = bgGradients[app.bg];
    final pages = [
      DevicesPage(onOpen: () => setState(() => tab = 1)),
      const RemotePage(),
      const SettingsPage(),
    ];
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: g,
            stops: const [0, .55, 1]),
      ),
      child: Container(
        color: Colors.black.withOpacity(app.dim),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            title: Text(app.t('app'),
                style: const TextStyle(fontWeight: FontWeight.w800)),
            actions: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'ar', label: Text('عربي')),
                    ButtonSegment(value: 'en', label: Text('EN')),
                  ],
                  selected: {app.lang},
                  onSelectionChanged: (s) => app.change(() => app.lang = s.first),
                ),
              ),
            ],
          ),
          body: SafeArea(child: pages[tab]),
          bottomNavigationBar: NavigationBar(
            backgroundColor: Colors.black.withOpacity(.35),
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: [
              NavigationDestination(
                  icon: const Icon(Icons.home_outlined), label: app.t('devices')),
              NavigationDestination(
                  icon: const Icon(Icons.settings_remote), label: app.t('remote')),
              NavigationDestination(
                  icon: const Icon(Icons.tune), label: app.t('settings')),
            ],
          ),
        ),
      ),
    );
  }
}

Widget glass({required Widget child, EdgeInsets? pad, VoidCallback? onTap}) {
  final r = BorderRadius.circular(app.shape == 'square' ? 10 : 22);
  return Material(
    color: Colors.black.withOpacity(.35),
    shape: RoundedRectangleBorder(
        borderRadius: r, side: const BorderSide(color: Colors.white24)),
    child: InkWell(
      borderRadius: r,
      onTap: onTap,
      child: Padding(padding: pad ?? const EdgeInsets.all(14), child: child),
    ),
  );
}

// ===== Devices page =====
class DevicesPage extends StatelessWidget {
  final VoidCallback onOpen;
  const DevicesPage({super.key, required this.onOpen});
  @override
  Widget build(BuildContext context) {
    return ListView(padding: const EdgeInsets.all(16), children: [
      Wrap(spacing: 12, runSpacing: 12, children: [
        for (final d in app.devs)
          SizedBox(
            width: app.icon + 110,
            child: glass(
              onTap: () {
                app.change(() => app.sel = d.id);
                onOpen();
              },
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  width: app.icon,
                  height: app.icon,
                  decoration: BoxDecoration(
                    color: app.sel == d.id
                        ? app.accentColor.withOpacity(.35)
                        : Colors.white12,
                    borderRadius: BorderRadius.circular(app.radius(app.icon)),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Icon(Icons.tv, size: app.icon * .5),
                ),
                const SizedBox(height: 8),
                Text(d.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                if (app.showVer) ...[
                  Text(profileById(d.profile).name,
                      style: const TextStyle(fontSize: 12, color: Colors.white70)),
                  Text('${d.model} · ${d.ver}',
                      style: const TextStyle(fontSize: 12, color: Colors.white70)),
                ],
              ]),
            ),
          ),
        SizedBox(
          width: app.icon + 110,
          height: app.icon + 90,
          child: glass(
            onTap: () => addDialog(context),
            child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.add, size: 32),
              Text(app.t('add')),
            ])),
          ),
        ),
      ]),
      if (app.haEntities.isNotEmpty) ...[
        const SizedBox(height: 20),
        Text('Home Assistant', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        const SizedBox(height: 10),
        Wrap(spacing: 12, runSpacing: 12, children: [
          for (final e in app.haEntities)
            SizedBox(
              width: app.icon + 110,
              child: glass(
                onTap: () => showModalBottomSheet(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => SingleChildScrollView(
                    child: HaControls(client: app.ha!, entity: e, t: app.t),
                  ),
                ).then((_) => app.refreshHa()),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    width: app.icon,
                    height: app.icon,
                    decoration: BoxDecoration(
                      color: e.state == 'on' ? app.accentColor.withOpacity(.35) : Colors.white12,
                      borderRadius: BorderRadius.circular(app.radius(app.icon)),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Icon(haIcon(e.domain), size: app.icon * .5),
                  ),
                  const SizedBox(height: 8),
                  Text(e.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                  if (app.showVer)
                    Text('${e.domain} · ${e.state}', style: const TextStyle(fontSize: 12, color: Colors.white70)),
                ]),
              ),
            ),
        ]),
      ],
    ]);
  }

  void addDialog(BuildContext context) {
    final name = TextEditingController(),
        model = TextEditingController(),
        ver = TextEditingController();
    var prof = profiles.first.id;
    showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(app.t('add')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: InputDecoration(labelText: app.t('name'))),
              DropdownButtonFormField<String>(
                value: prof,
                decoration: InputDecoration(labelText: app.t('brand')),
                items: [
                  for (final p in profiles)
                    DropdownMenuItem(value: p.id, child: Text(p.name))
                ],
                onChanged: (v) => set(() => prof = v!),
              ),
              TextField(controller: model, decoration: InputDecoration(labelText: app.t('model'))),
              TextField(controller: ver, decoration: InputDecoration(labelText: app.t('version'))),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(app.t('cancel'))),
            FilledButton(
              onPressed: () {
                if (name.text.trim().isEmpty) return;
                final id = DateTime.now().millisecondsSinceEpoch.toString();
                app.change(() {
                  app.devs.add(Dev(id, name.text.trim(), prof, model.text.trim(), ver.text.trim()));
                  app.sel = id;
                });
                Navigator.pop(c);
              },
              child: Text(app.t('save')),
            ),
          ],
        ),
      ),
    );
  }
}

// ===== Remote page =====
class RemotePage extends StatelessWidget {
  const RemotePage({super.key});

  Future<void> send(BuildContext c, IrProfile p, String key) =>
      sendFrame(c, p.frame(key), key);

  Future<void> sendFrame(BuildContext c, IrFrame? f, String key) async {
    final m = ScaffoldMessenger.of(c);
    m.hideCurrentSnackBar();
    if (f == null) {
      m.showSnackBar(SnackBar(content: Text(app.t('noCode'))));
      return;
    }
    if (!await IrService.hasEmitter()) {
      m.showSnackBar(SnackBar(content: Text(app.t('noIr'))));
      return;
    }
    final ok = await IrService.transmit(f.freq, f.pattern);
    m.showSnackBar(SnackBar(
        duration: const Duration(milliseconds: 900),
        content: Text('${app.t('sent')}: $key${ok ? '' : ' ✗'}')));
  }

  void addCustomDialog(BuildContext context, Dev d) {
    final label = TextEditingController(), f1 = TextEditingController(), f2 = TextEditingController();
    var mode = 'pronto';
    showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(app.t('addBtn')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: label, decoration: InputDecoration(labelText: app.t('label'))),
              DropdownButtonFormField<String>(
                value: mode,
                items: [
                  DropdownMenuItem(value: 'pronto', child: Text(app.t('pronto'))),
                  DropdownMenuItem(value: 'nec', child: Text(app.t('nec'))),
                ],
                onChanged: (v) => set(() => mode = v!),
              ),
              TextField(
                controller: f1,
                maxLines: mode == 'pronto' ? 4 : 1,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: mode == 'pronto' ? app.t('code') : app.t('addr')),
              ),
              if (mode == 'nec')
                TextField(
                  controller: f2,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: app.t('cmd')),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(app.t('cancel'))),
            FilledButton(
              onPressed: () {
                final b = CustomBtn(label.text.trim(), mode, f1.text.trim(), f2.text.trim());
                if (b.label.isEmpty || b.frame() == null) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(app.t('badCode'))));
                  return;
                }
                app.change(() => d.custom.add(b));
                Navigator.pop(c);
              },
              child: Text(app.t('save')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final matches = app.devs.where((d) => d.id == app.sel);
    if (matches.isEmpty) {
      return Center(child: Text(app.devs.isEmpty ? app.t('none') : app.t('pick')));
    }
    final d = matches.first;
    final p = profileById(d.profile);
    Widget b(Object label, String key, {Color? color}) {
      final s = app.btn;
      return SizedBox(
        width: label is String && label.length > 2 ? s * 1.5 : s,
        height: s,
        child: Material(
          color: color ?? Colors.white12,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(app.shape == 'circle' ? s / 2 : app.shape == 'square' ? 10 : 18),
              side: const BorderSide(color: Colors.white24)),
          child: InkWell(
            borderRadius: BorderRadius.circular(app.shape == 'circle' ? s / 2 : 18),
            onTap: () => send(context, p, key),
            child: Center(
                child: label is IconData
                    ? Icon(label, size: s * .42)
                    : Text(label as String,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: s * .26))),
          ),
        ),
      );
    }

    const gap = SizedBox(width: 8, height: 8);
    return ListView(padding: const EdgeInsets.all(16), children: [
      glass(
        child: Column(children: [
          Text(d.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          Text('${p.name} · ${d.model} · ${d.ver}',
              textDirection: TextDirection.ltr,
              style: const TextStyle(color: Colors.white70, fontSize: 12.5)),
          if (p.codes.isNotEmpty) ...[
          const SizedBox(height: 14),
          Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
            b(Icons.power_settings_new, 'power', color: const Color(0xFFE5484D)),
            b(Icons.volume_off, 'mute'),
            b(app.t('input'), 'input'),
          ]),
          const SizedBox(height: 16),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            Column(children: [Text(app.t('vol')), gap, b(Icons.add, 'volUp'), gap, b(Icons.remove, 'volDown')]),
            Directionality(
              textDirection: TextDirection.ltr,
              child: Column(children: [
                b(Icons.keyboard_arrow_up, 'up'),
                gap,
                Row(mainAxisSize: MainAxisSize.min, children: [
                  b(Icons.keyboard_arrow_left, 'left'), gap,
                  b(app.t('ok'), 'ok', color: app.accentColor.withOpacity(.6)), gap,
                  b(Icons.keyboard_arrow_right, 'right'),
                ]),
                gap,
                b(Icons.keyboard_arrow_down, 'down'),
              ]),
            ),
            Column(children: [Text(app.t('ch')), gap, b(Icons.add, 'chUp'), gap, b(Icons.remove, 'chDown')]),
          ]),
          const SizedBox(height: 16),
          Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
            b(Icons.arrow_back, 'back'),
            b(Icons.home_outlined, 'home'),
            b(Icons.menu, 'menu'),
          ]),
          ],
          const SizedBox(height: 14),
          Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
            for (final cb in d.custom)
              GestureDetector(
                onLongPress: () => app.change(() => d.custom.remove(cb)),
                child: SizedBox(
                  height: app.btn,
                  child: FilledButton.tonal(
                    onPressed: () => sendFrame(context, cb.frame(), cb.label),
                    child: Text(cb.label),
                  ),
                ),
              ),
            SizedBox(
              height: app.btn,
              child: OutlinedButton.icon(
                onPressed: () => addCustomDialog(context, d),
                icon: const Icon(Icons.add),
                label: Text(app.t('addBtn')),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          Text(app.t('customHelp'), style: const TextStyle(fontSize: 11.5, color: Colors.white60)),
          const SizedBox(height: 12),
          Text(app.t('irNote'), style: const TextStyle(fontSize: 11.5, color: Colors.white60)),
        ]),
      ),
    ]);
  }
}

// ===== Settings page =====
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});
  @override
  Widget build(BuildContext context) {
    Widget title(String s) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 4),
        child: Text(s, style: const TextStyle(fontWeight: FontWeight.w700)));
    return ListView(padding: const EdgeInsets.all(16), children: [
      glass(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          title(app.t('bg')),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (var i = 0; i < bgGradients.length; i++)
              GestureDetector(
                onTap: () => app.change(() => app.bg = i),
                child: Container(
                  width: 60,
                  height: 60,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    gradient: LinearGradient(colors: bgGradients[i]),
                    border: Border.all(
                        color: app.bg == i ? app.accentColor : Colors.white24, width: 3),
                  ),
                ),
              ),
          ]),
          title('${app.t('dim')}: ${(app.dim * 100).round()}%'),
          Slider(value: app.dim, max: .8, onChanged: (v) => app.change(() => app.dim = v)),
        ]),
      ),
      const SizedBox(height: 12),
      glass(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          title('${app.t('iconSize')}: ${app.icon.round()}'),
          Slider(value: app.icon, min: 44, max: 120, onChanged: (v) => app.change(() => app.icon = v)),
          title('${app.t('btnSize')}: ${app.btn.round()}'),
          Slider(value: app.btn, min: 44, max: 84, onChanged: (v) => app.change(() => app.btn = v)),
          title(app.t('shape')),
          SegmentedButton<String>(
            segments: [
              for (final s in ['round', 'circle', 'square'])
                ButtonSegment(value: s, label: Text(app.t(s))),
            ],
            selected: {app.shape},
            onSelectionChanged: (s) => app.change(() => app.shape = s.first),
          ),
          title(app.t('accent')),
          Wrap(spacing: 10, children: [
            for (var i = 0; i < accents.length; i++)
              GestureDetector(
                onTap: () => app.change(() => app.accent = i),
                child: CircleAvatar(
                  radius: 20,
                  backgroundColor: accents[i],
                  child: app.accent == i ? const Icon(Icons.check, color: Colors.black) : null,
                ),
              ),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(app.t('showVer')),
            value: app.showVer,
            onChanged: (v) => app.change(() => app.showVer = v),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      const HaSettings(),
      const SizedBox(height: 12),
      glass(
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          OutlinedButton(
            onPressed: () => app.change(() {
              app.dim = .35; app.icon = 72; app.btn = 60; app.shape = 'round';
              app.accent = 0; app.bg = 0; app.showVer = true;
            }),
            child: Text(app.t('reset')),
          ),
          if (app.sel != null)
            OutlinedButton(
              onPressed: () => app.change(() {
                app.devs.removeWhere((d) => d.id == app.sel);
                app.sel = null;
              }),
              child: Text(app.t('delete')),
            ),
        ]),
      ),
    ]);
  }
}

class HaSettings extends StatefulWidget {
  const HaSettings({super.key});
  @override
  State<HaSettings> createState() => _HaSettingsState();
}

class _HaSettingsState extends State<HaSettings> {
  final url = TextEditingController(text: app.haUrl);
  final token = TextEditingController(text: app.haToken);
  bool busy = false;

  @override
  Widget build(BuildContext context) {
    return glass(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(app.t('ha'), style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(app.t('haHelp'), style: const TextStyle(fontSize: 12, color: Colors.white60)),
        TextField(
          controller: url,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: app.t('haUrl'), hintText: 'http://192.168.1.10:8123'),
        ),
        TextField(
          controller: token,
          obscureText: true,
          textDirection: TextDirection.ltr,
          decoration: InputDecoration(labelText: app.t('haToken')),
        ),
        const SizedBox(height: 10),
        FilledButton(
          onPressed: busy
              ? null
              : () async {
                  setState(() => busy = true);
                  app.change(() {
                    app.haUrl = url.text.trim();
                    app.haToken = token.text.trim();
                  });
                  await app.refreshHa();
                  if (mounted) setState(() => busy = false);
                },
          child: Text(app.t('connect')),
        ),
        if (app.haMsg.isNotEmpty)
          Padding(padding: const EdgeInsets.only(top: 8), child: Text(app.haMsg, style: const TextStyle(fontSize: 12))),
      ]),
    );
  }
}
