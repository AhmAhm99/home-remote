import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ===== IR service (Android ConsumerIrManager) =====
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

// ===== IR encoders =====
class IrFrame {
  final int freq;
  final List<int> pattern;
  const IrFrame(this.freq, this.pattern);
}

List<int> _word32(int word, {int h1 = 9000, int h2 = 4500}) {
  final p = <int>[h1, h2];
  for (var i = 0; i < 32; i++) {
    p.add(560);
    p.add(((word >> i) & 1) == 1 ? 1690 : 560);
  }
  p.add(560);
  return p;
}

List<int> _nec(int addr, int cmd) =>
    _word32((addr & 0xFF) | ((~addr & 0xFF) << 8) | ((cmd & 0xFF) << 16) | ((~cmd & 0xFF) << 24));

List<int> _samsung(int addr, int cmd) => _word32(
    (addr & 0xFF) | ((addr & 0xFF) << 8) | ((cmd & 0xFF) << 16) | ((~cmd & 0xFF) << 24),
    h1: 4500,
    h2: 4500);

List<int> _sirc(int cmd, int addr, int addrBits) {
  final p = <int>[2400, 600];
  final bits = (cmd & 0x7F) | (addr << 7);
  for (var i = 0; i < 7 + addrBits; i++) {
    p.add(((bits >> i) & 1) == 1 ? 1200 : 600);
    p.add(600);
  }
  return p;
}

enum IrProto { nec, samsung32, sirc12 }

class IrProfile {
  final String id, name;
  final IrProto proto;
  final int address;
  final Map<String, int> codes;
  const IrProfile(this.id, this.name, this.proto, this.address, this.codes);

  IrFrame? frame(String key) {
    final c = codes[key];
    if (c == null) return null;
    switch (proto) {
      case IrProto.nec:
        return IrFrame(38000, _nec(address, c));
      case IrProto.samsung32:
        return IrFrame(38000, _samsung(address, c));
      case IrProto.sirc12:
        return IrFrame(40000, _sirc(c, address, 5));
    }
  }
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
    profiles.firstWhere((p) => p.id == id, orElse: () => profiles.last);

String pickProfile(String type, String brand) {
  final b = brand.toLowerCase();
  if (type == 'tv') {
    if (b == 'samsung') return 'samsung_tv';
    if (b == 'lg') return 'lg_tv';
    if (b == 'sony') return 'sony_tv';
  }
  return 'custom';
}

IrFrame? necFrame(int? addr, int? cmd) {
  if (addr == null || cmd == null || addr < 0 || addr > 255 || cmd < 0 || cmd > 255) return null;
  return IrFrame(38000, _nec(addr, cmd));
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
  factory CustomBtn.raw(String label, IrFrame f) =>
      CustomBtn(label, 'raw', '${f.freq}', f.pattern.join(','));
  IrFrame? frame() {
    try {
      if (type == 'pronto') return parsePronto(a);
      if (type == 'raw') {
        return IrFrame(int.parse(a), b.split(',').map(int.parse).toList());
      }
      return necFrame(int.tryParse(a.trim(), radix: 16), int.tryParse(b.trim(), radix: 16));
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {'label': label, 'type': type, 'a': a, 'b': b};
  factory CustomBtn.fromJson(Map<String, dynamic> j) =>
      CustomBtn(j['label'], j['type'], j['a'], j['b'] ?? '');
}

// ===== Flipper-IRDB (.ir files) parser =====
List<int> _hex(String s) =>
    s.trim().split(RegExp(r'\s+')).map((e) => int.tryParse(e, radix: 16) ?? 0).toList();

IrFrame? _fromParsed(String proto, String a, String c) {
  final ab = _hex(a), cb = _hex(c);
  if (ab.isEmpty || cb.isEmpty) return null;
  final a1 = ab.length > 1 ? ab[1] : 0;
  final c1 = cb.length > 1 ? cb[1] : 0;
  switch (proto) {
    case 'NEC':
      return IrFrame(38000, _nec(ab[0], cb[0]));
    case 'NECext':
      return IrFrame(38000, _word32((ab[0] | (a1 << 8)) | ((cb[0] | (c1 << 8)) << 16)));
    case 'Samsung32':
      return IrFrame(38000, _samsung(ab[0], cb[0]));
    case 'SIRC':
      return IrFrame(40000, _sirc(cb[0], ab[0], 5));
    case 'SIRC15':
      return IrFrame(40000, _sirc(cb[0], ab[0], 8));
    case 'SIRC20':
      return IrFrame(40000, _sirc(cb[0], ab[0] | (a1 << 8), 13));
  }
  return null;
}

List<CustomBtn> parseIr(String text) {
  final out = <CustomBtn>[];
  for (final block in text.split(RegExp(r'^#', multiLine: true))) {
    final m = <String, String>{};
    for (final l in block.split('\n')) {
      final i = l.indexOf(':');
      if (i > 0) m[l.substring(0, i).trim()] = l.substring(i + 1).trim();
    }
    final name = m['name'];
    if (name == null) continue;
    IrFrame? f;
    if (m['type'] == 'raw') {
      final fr = int.tryParse(m['frequency'] ?? '') ?? 38000;
      final d = (m['data'] ?? '')
          .split(RegExp(r'\s+'))
          .map((e) => int.tryParse(e))
          .whereType<int>()
          .toList();
      if (d.length >= 2) f = IrFrame(fr, d);
    } else if (m['type'] == 'parsed') {
      f = _fromParsed(m['protocol'] ?? '', m['address'] ?? '', m['command'] ?? '');
    }
    if (f != null) out.add(CustomBtn.raw(name, f));
  }
  return out;
}

Future<String> httpGet(String url) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final r = await c.getUrl(Uri.parse(url));
    r.headers.set('User-Agent', 'home-remote');
    final res = await r.close().timeout(const Duration(seconds: 25));
    final txt = await res.transform(utf8.decoder).join();
    if (res.statusCode >= 300) throw HttpException('HTTP ${res.statusCode}');
    return txt;
  } finally {
    c.close();
  }
}

IconData? iconFor(String raw) {
  final n = raw.toLowerCase().replaceAll('_', ' ').trim();
  bool has(String s) => n.contains(s);
  if (has('mute')) return Icons.volume_off;
  if (has('vol') && (has('up') || has('+'))) return Icons.volume_up;
  if (has('vol') && (has('down') || has('-'))) return Icons.volume_down;
  if (has('power') || n == 'on' || n == 'off' || has('standby') || has('pwr')) {
    return Icons.power_settings_new;
  }
  if (has('menu')) return Icons.menu;
  if (has('home')) return Icons.home_outlined;
  if (has('back') || has('return') || has('exit')) return Icons.arrow_back;
  if (has('input') || has('source')) return Icons.input;
  if (has('pause')) return Icons.pause;
  if (has('play')) return Icons.play_arrow;
  if (has('stop')) return Icons.stop;
  if (has('next') || has('ff') || has('fwd')) return Icons.skip_next;
  if (has('prev') || has('rew')) return Icons.skip_previous;
  if (RegExp(r'^(up|arrow up|nav up)$').hasMatch(n)) return Icons.keyboard_arrow_up;
  if (RegExp(r'^(down|arrow down|nav down)$').hasMatch(n)) return Icons.keyboard_arrow_down;
  if (RegExp(r'^(left|arrow left|nav left)$').hasMatch(n)) return Icons.keyboard_arrow_left;
  if (RegExp(r'^(right|arrow right|nav right)$').hasMatch(n)) return Icons.keyboard_arrow_right;
  if (has('swing')) return Icons.swap_vert;
  if (has('fan')) return Icons.air;
  if (has('timer') || has('sleep')) return Icons.timer;
  if (has('mode')) return Icons.tune;
  return null;
}

// ===== Strings (Arabic / English) =====
const strings = <String, Map<String, String>>{
  'ar': {
    'app': 'ريموت المنزل', 'devices': 'الأجهزة', 'remote': 'الريموت', 'settings': 'الإعدادات',
    'add': 'إضافة جهاز', 'name': 'اسم الجهاز', 'brand': 'الشركة', 'model': 'الطراز',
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
    'customHelp': 'اضغط مطولاً على أي زر لحذفه.',
    'okSize': 'حجم زر OK', 'otherBtns': 'أزرار أخرى', 'numbers': 'الأرقام', 'edit': 'تعديل الجهاز',
    'noCodesHint': 'لا توجد أزرار بعد. حمّل أكواد IR من تبويب الإعدادات.',
    'rename': 'تغيير اسم الجهاز', 'irSetup': 'أكواد IR للجهاز', 'manageDevices': 'إدارة الأجهزة (الاسم، الغرفة، الحذف)',
    'hello': 'منزلي', 'room': 'الغرفة', 'allRooms': 'الكل',
    'r_living': 'غرفة المعيشة', 'r_bedroom': 'غرفة النوم', 'r_kitchen': 'المطبخ', 'r_office': 'المكتب', 'r_other': 'أخرى',
    'pickType': 'نوع الجهاز', 'pickBrand': 'الشركة المصنعة', 'brandOther': 'أخرى', 'irdb': 'تحميل أكواد IR من الإنترنت',
    'loaded': 'تم تحميل %n زر', 'noButtons': 'لا توجد أزرار مدعومة في هذا الملف.', 'search': 'بحث',
    'clear': 'مسح الأزرار', 'buttons': 'الأزرار', 'count': 'جهاز', 'irdbHelp': 'اختر النوع ثم الشركة ثم الطراز. المصدر: قاعدة بيانات Flipper-IRDB المفتوحة.',
    't_tv': 'تلفزيون', 't_ac': 'مكيّف', 't_fan': 'مروحة', 't_speaker': 'سماعة / ساوندبار', 't_receiver': 'مضخم صوت',
    't_stb': 'ريسيفر / ستالايت', 't_projector': 'بروجكتر', 't_streamer': 'جهاز بث', 't_light': 'إضاءة',
    't_dvd': 'مشغل DVD / بلوراي', 't_console': 'جهاز ألعاب', 't_camera': 'كاميرا مراقبة', 't_doorbell': 'جرس باب ذكي',
    't_alarm': 'نظام إنذار', 't_plug': 'مقبس / مفتاح ذكي', 't_thermostat': 'ثرموستات', 't_cooler': 'مبردة هواء',
    't_waterheater': 'سخان ماء', 't_washer': 'غسالة', 't_fridge': 'ثلاجة', 't_garage': 'باب كراج / بوابة', 't_router': 'راوتر / شبكة',
    'suggested': 'اقتراحات الطرازات (اختياري)',
    't_heater': 'مدفأة', 't_purifier': 'منقي هواء', 't_vacuum': 'مكنسة', 't_lock': 'قفل ذكي', 't_curtain': 'ستائر', 't_other': 'أخرى',
  },
  'en': {
    'app': 'Home Remote', 'devices': 'Devices', 'remote': 'Remote', 'settings': 'Settings',
    'add': 'Add device', 'name': 'Device name', 'brand': 'Brand', 'model': 'Model',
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
    'customHelp': 'Long-press any button to delete it.',
    'okSize': 'OK button size', 'otherBtns': 'Other buttons', 'numbers': 'Numbers', 'edit': 'Edit device',
    'noCodesHint': 'No buttons yet. Load IR codes from the Settings tab.',
    'rename': 'Rename device', 'irSetup': 'IR codes for', 'manageDevices': 'Manage devices (name, room, delete)',
    'hello': 'My home', 'room': 'Room', 'allRooms': 'All',
    'r_living': 'Living room', 'r_bedroom': 'Bedroom', 'r_kitchen': 'Kitchen', 'r_office': 'Office', 'r_other': 'Other',
    'pickType': 'Device type', 'pickBrand': 'Brand', 'brandOther': 'Other', 'irdb': 'Load IR codes online',
    'loaded': 'Loaded %n buttons', 'noButtons': 'No supported buttons in this file.', 'search': 'Search',
    'clear': 'Clear buttons', 'buttons': 'Buttons', 'count': 'devices', 'irdbHelp': 'Pick the type, then brand, then model. Source: the open Flipper-IRDB database.',
    't_tv': 'TV', 't_ac': 'Air conditioner', 't_fan': 'Fan', 't_speaker': 'Speaker / Soundbar', 't_receiver': 'AV receiver',
    't_stb': 'Set-top box', 't_projector': 'Projector', 't_streamer': 'Streamer', 't_light': 'Lighting',
    't_dvd': 'DVD / Blu-ray', 't_console': 'Game console', 't_camera': 'Camera', 't_doorbell': 'Smart doorbell',
    't_alarm': 'Alarm system', 't_plug': 'Smart plug / switch', 't_thermostat': 'Thermostat', 't_cooler': 'Air cooler',
    't_waterheater': 'Water heater', 't_washer': 'Washing machine', 't_fridge': 'Refrigerator', 't_garage': 'Garage door / gate', 't_router': 'Router / network',
    'suggested': 'Suggested models (optional)',
    't_heater': 'Heater', 't_purifier': 'Air purifier', 't_vacuum': 'Vacuum', 't_lock': 'Smart lock', 't_curtain': 'Curtains', 't_other': 'Other',
  },
};

// ===== Device catalog: types and brands =====
class TypeInfo {
  final String id;
  final IconData icon;
  final Color color;
  final List<String> brands;
  const TypeInfo(this.id, this.icon, this.color, this.brands);
}

const typeInfos = <TypeInfo>[
  TypeInfo('tv', Icons.tv, Color(0xFF4C8DFF), [
    'Samsung', 'LG', 'Sony', 'TCL', 'Hisense', 'Xiaomi', 'Philips', 'Panasonic', 'Toshiba', 'Sharp',
    'Haier', 'Skyworth', 'Vizio', 'Hitachi', 'Sanyo', 'JVC', 'Grundig', 'Telefunken', 'Konka',
    'Changhong', 'Nikai', 'Star-X', 'Geepas', 'Haiwa', 'Tornado', 'Fresh', 'Sansui', 'Funai', 'Insignia', 'Roku TV',
    'Akai', 'Blaupunkt', 'Medion', 'Loewe', 'Metz', 'Aiwa', 'Vestel', 'Beko', 'Daewoo', 'Westinghouse', 'Hyundai', 'Polaroid', 'Orient', 'Kiriazi', 'Ikon', 'Smart Tech',
  ]),
  TypeInfo('ac', Icons.ac_unit, Color(0xFF22C7E6), [
    'LG', 'Samsung', 'Gree', 'Midea', 'Carrier', 'Daikin', 'Mitsubishi Electric', 'Mitsubishi Heavy',
    'Panasonic', 'Hisense', 'Haier', 'TCL', 'Toshiba', 'Fujitsu', 'Hitachi', 'Sharp', 'Trane', 'York',
    'Nikai', 'Kelvinator', 'Whirlpool', 'Electrolux', 'Bosch', 'Beko', 'Tornado', 'Fresh', 'Zamil',
    'General', 'O General', 'Gibson', 'Sumo', 'Super General', 'Haam', 'Kenwood', 'Aux', 'Chigo',
  ]),
  TypeInfo('fan', Icons.air, Color(0xFF2DD4A7), [
    'Dyson', 'Xiaomi', 'Rowenta', 'Honeywell', 'Philips', 'Bionaire', 'Lasko', 'Vornado', 'Tornado',
    'Panasonic', 'Midea', 'Dreo', 'Black+Decker', 'Geepas', 'Olsenmark', 'Toshiba', 'Hunter', 'Hampton Bay',
  ]),
  TypeInfo('speaker', Icons.speaker, Color(0xFFA78BFA), [
    'Sonos', 'JBL', 'Bose', 'Samsung', 'LG', 'Sony', 'Yamaha', 'Harman Kardon', 'Philips', 'Polk',
    'Denon', 'Marshall', 'Edifier', 'Creative', 'Logitech', 'Xiaomi', 'Bang & Olufsen', 'Klipsch', 'Vizio', 'TCL',
  ]),
  TypeInfo('receiver', Icons.surround_sound, Color(0xFF8B5CF6), [
    'Denon', 'Marantz', 'Yamaha', 'Onkyo', 'Pioneer', 'Sony', 'Harman Kardon', 'Anthem', 'NAD',
    'Cambridge Audio', 'Arcam', 'Rotel', 'Integra', 'Sherwood', 'Kenwood',
  ]),
  TypeInfo('stb', Icons.settings_input_antenna, Color(0xFFFB923C), [
    'Dish', 'Sky', 'Cisco', 'Motorola', 'Arris', 'Humax', 'Echostar', 'Strong', 'Starsat', 'Geant',
    'Hellobox', 'Dreambox', 'Openbox', 'Tiger', 'Jazeera', 'OSN', 'beIN', 'STC TV', 'Zain', 'Etisalat', 'Technomate',
  ]),
  TypeInfo('projector', Icons.video_camera_back, Color(0xFFF472B6), [
    'Epson', 'BenQ', 'Optoma', 'ViewSonic', 'Sony', 'Panasonic', 'Acer', 'Xiaomi', 'Anker Nebula',
    'LG', 'Samsung', 'NEC', 'InFocus', 'Hitachi', 'Casio', 'Vivitek', 'Sharp', 'Dell',
  ]),
  TypeInfo('streamer', Icons.cast, Color(0xFFEF4444), [
    'Apple TV', 'Roku', 'Amazon Fire TV', 'Google Chromecast', 'Nvidia Shield', 'Xiaomi Mi Box',
    'Android TV Box', 'Formuler', 'MAG', 'Zidoo', 'Mecool', 'Homatics', 'Tanix',
  ]),
  TypeInfo('light', Icons.lightbulb, Color(0xFFFACC15), [
    'Philips Hue', 'IKEA Tradfri', 'Yeelight', 'LIFX', 'Nanoleaf', 'TP-Link Kasa', 'Govee', 'Sengled',
    'Aqara', 'Tuya', 'Shelly', 'WiZ', 'Ledvance', 'Osram', 'Xiaomi', 'Sonoff', 'Eufy',
  ]),
  TypeInfo('heater', Icons.whatshot, Color(0xFFF97316), [
    'De\'Longhi', 'Dyson', 'Honeywell', 'Rowenta', 'Vornado', 'Lasko', 'Midea', 'Xiaomi', 'Tornado',
    'Olsenmark', 'Geepas', 'Stiebel Eltron', 'Mill',
  ]),
  TypeInfo('purifier', Icons.eco, Color(0xFF4ADE80), [
    'Dyson', 'Xiaomi', 'Philips', 'Blueair', 'Coway', 'Levoit', 'Sharp', 'Honeywell', 'Samsung', 'LG', 'IQAir', 'Winix',
  ]),
  TypeInfo('vacuum', Icons.cleaning_services, Color(0xFF6366F1), [
    'Roborock', 'iRobot Roomba', 'Xiaomi', 'Ecovacs', 'Dreame', 'Eufy', 'Shark', 'Samsung', 'LG', 'Narwal', 'Dyson',
  ]),
  TypeInfo('lock', Icons.lock, Color(0xFF94A3B8), [
    'Yale', 'Aqara', 'Xiaomi', 'Samsung', 'August', 'Schlage', 'Nuki', 'Ultraloq', 'Eufy', 'Philips', 'Hafele', 'TTLock', 'Kwikset',
  ]),
  TypeInfo('curtain', Icons.blinds, Color(0xFFD6A86A), [
    'Aqara', 'Somfy', 'Dooya', 'Xiaomi', 'Tuya', 'Zemismart', 'IKEA', 'SwitchBot', 'Lutron', 'Hunter Douglas', 'Graywind',
  ]),
  TypeInfo('dvd', Icons.album, Color(0xFFE879F9), [
    'Sony', 'Samsung', 'LG', 'Panasonic', 'Philips', 'Pioneer', 'Toshiba', 'Yamaha', 'Oppo', 'Denon', 'Magnavox', 'Cambridge Audio',
  ]),
  TypeInfo('console', Icons.sports_esports, Color(0xFF3B82F6), [
    'PlayStation', 'Xbox', 'Nintendo Switch', 'Steam Deck', 'ASUS ROG Ally', 'Meta Quest',
  ]),
  TypeInfo('camera', Icons.videocam, Color(0xFF64748B), [
    'Hikvision', 'Dahua', 'Ezviz', 'Reolink', 'TP-Link Tapo', 'Xiaomi', 'Imou', 'Arlo', 'Ring', 'Wyze', 'Eufy', 'Google Nest', 'Blink', 'Uniview', 'Axis',
  ]),
  TypeInfo('doorbell', Icons.notifications_active, Color(0xFFF59E0B), [
    'Ring', 'Google Nest', 'Arlo', 'Eufy', 'Ezviz', 'Reolink', 'TP-Link Tapo', 'Xiaomi', 'Aqara', 'Hikvision', 'Dahua', 'Imou', 'Wyze', 'Yale',
  ]),
  TypeInfo('alarm', Icons.security, Color(0xFFEF4444), [
    'Ajax', 'Ring', 'Honeywell', 'Bosch', 'Hikvision', 'Dahua', 'Aqara', 'Yale', 'Abode', 'SimpliSafe', 'Paradox', 'DSC', 'Visonic', 'Tuya',
  ]),
  TypeInfo('plug', Icons.power, Color(0xFF14B8A6), [
    'TP-Link Kasa', 'Tuya', 'Sonoff', 'Shelly', 'Xiaomi', 'Aqara', 'Meross', 'Wemo', 'IKEA', 'Gosund', 'Zemismart', 'Broadlink', 'Philips Hue',
  ]),
  TypeInfo('thermostat', Icons.thermostat, Color(0xFFFB7185), [
    'Google Nest', 'Ecobee', 'Honeywell', 'Tado', 'Netatmo', 'Danfoss', 'Tuya', 'Sensibo', 'Aqara', 'Hive', 'Bosch',
  ]),
  TypeInfo('cooler', Icons.water_drop, Color(0xFF38BDF8), [
    'Symphony', 'Honeywell', 'Crompton', 'Bajaj', 'Havells', 'Tornado', 'Kenwood', 'Olsenmark', 'Geepas', 'Midea', 'Xiaomi', 'Fresh', 'Zamil',
  ]),
  TypeInfo('waterheater', Icons.shower, Color(0xFFF97316), [
    'Ariston', 'Atlantic', 'Bosch', 'Rheem', 'Stiebel Eltron', 'Ferroli', 'Vaillant', 'Midea', 'Tornado', 'Fresh', 'Zanussi', 'Electrolux', 'Haier',
  ]),
  TypeInfo('washer', Icons.local_laundry_service, Color(0xFF60A5FA), [
    'Samsung', 'LG', 'Bosch', 'Siemens', 'Whirlpool', 'Beko', 'Electrolux', 'Haier', 'Midea', 'Hisense', 'Candy', 'Hotpoint', 'Miele',
    'Panasonic', 'Toshiba', 'Tornado', 'Fresh', 'Zanussi', 'Ariston', 'Indesit',
  ]),
  TypeInfo('fridge', Icons.kitchen, Color(0xFF22D3EE), [
    'Samsung', 'LG', 'Bosch', 'Siemens', 'Whirlpool', 'Beko', 'Electrolux', 'Haier', 'Hisense', 'Hitachi', 'Panasonic', 'Sharp',
    'Toshiba', 'Midea', 'Tornado', 'Fresh', 'Kiriazi', 'Zanussi', 'Gorenje', 'Miele',
  ]),
  TypeInfo('garage', Icons.garage, Color(0xFFA3A3A3), [
    'Chamberlain', 'LiftMaster', 'Somfy', 'Nice', 'BFT', 'FAAC', 'Came', 'Genie', 'Merlin', 'Tuya', 'Shelly', 'Ryobi', 'Sonoff',
  ]),
  TypeInfo('router', Icons.router, Color(0xFF8B8BFF), [
    'TP-Link', 'Huawei', 'ZTE', 'Xiaomi', 'ASUS', 'Netgear', 'D-Link', 'Linksys', 'Ubiquiti', 'Mikrotik', 'Tenda', 'Cisco', 'Synology',
  ]),
  TypeInfo('other', Icons.devices_other, Color(0xFF9CA3AF), []),
];

TypeInfo typeOf(String id) =>
    typeInfos.firstWhere((t) => t.id == id, orElse: () => typeInfos.last);


// ===== Model suggestions (key: type|brand). Common models, not exhaustive. =====
const modelCatalog = <String, List<String>>{
  'tv|Samsung': ['QN90C', 'QN90B', 'QN85C', 'S95C OLED', 'S90D', 'Q60C', 'Q70C', 'Q80C', 'The Frame', 'Crystal UHD CU7000', 'CU8000', 'AU7000'],
  'tv|LG': ['OLED C3', 'OLED C4', 'OLED G3', 'OLED B3', 'QNED85', 'NanoCell 75', 'UQ7500', 'UR7800', 'UP7500'],
  'tv|Sony': ['Bravia XR A80L', 'Bravia XR A95L', 'X90L', 'X85J', 'X80J', 'KD-55X80J', 'W830K'],
  'tv|TCL': ['C645', 'C735', 'C805', 'P635', 'P745', 'S5400', 'Q6'],
  'tv|Hisense': ['A6', 'A7', 'U6', 'U7', 'U8', 'E7'],
  'tv|Xiaomi': ['TV A Pro', 'TV A2', 'TV Q1', 'TV P1', 'TV F2'],
  'tv|Philips': ['The One PUS8518', 'OLED808', '6900 series', '7000 series'],
  'tv|Panasonic': ['HX800', 'JX800', 'LX800'],
  'ac|LG': ['DUALCOOL', 'Artcool', 'Dual Inverter V', 'Libero'],
  'ac|Samsung': ['WindFree', 'Digital Inverter', 'AR09', 'AR12'],
  'ac|Gree': ['Pular', 'Lomo', 'Amber', 'Bora'],
  'ac|Midea': ['Xtreme Save', 'Blanc', 'Breezeless', 'MSAF'],
  'ac|Carrier': ['Optimax', 'Xpower', 'Crystal', '42K'],
  'ac|Daikin': ['Perfera', 'Emura', 'Sensira', 'FTXM'],
  'ac|Mitsubishi Electric': ['MSZ-LN', 'MSZ-AP', 'MSZ-GE', 'MSZ-HR'],
  'ac|Panasonic': ['Etherea', 'CS-XU', 'CS-Z'],
  'ac|Haier': ['Tundra', 'Flexis', 'Pearl'],
  'ac|TCL': ['Elite', 'Miracle', 'TAC'],
  'ac|Hisense': ['Energy Pro', 'Wings', 'AS'],
  'ac|Toshiba': ['Seiya', 'Daiseikai', 'Shorai'],
  'fan|Dyson': ['Pure Cool TP07', 'Pure Cool Link', 'Cool AM07', 'Purifier Cool TP04'],
  'fan|Xiaomi': ['Smart Standing Fan 2', 'Standing Fan 1X', 'Smart Tower Fan'],
  'fan|Rowenta': ['Turbo Silence Extreme', 'Eole Infinite'],
  'fan|Honeywell': ['QuietSet', 'HT-900', 'TurboForce'],
  'fan|Philips': ['CX5535', 'CX3550'],
  'speaker|Sonos': ['Beam', 'Arc', 'Ray', 'Era 100', 'Era 300', 'Move 2', 'Roam'],
  'speaker|JBL': ['Bar 500', 'Bar 800', 'Charge 5', 'Flip 6', 'Boombox 3', 'PartyBox 310'],
  'speaker|Bose': ['Smart Soundbar 600', 'Smart Ultra Soundbar', 'SoundLink Flex', 'Home Speaker 500'],
  'speaker|Samsung': ['HW-Q990C', 'HW-Q800C', 'HW-B550', 'Music Frame'],
  'speaker|LG': ['S95QR', 'S80QY', 'SP8YA', 'XBOOM Go'],
  'speaker|Sony': ['HT-A7000', 'HT-A5000', 'HT-S400', 'SRS-XB43'],
  'speaker|Yamaha': ['SR-B40A', 'True X Bar 50A', 'MusicCast 50'],
  'speaker|Harman Kardon': ['Citation Bar', 'Aura Studio 4', 'Onyx Studio 8'],
  'receiver|Denon': ['AVR-X3800H', 'AVR-X2800H', 'AVR-S760H', 'AVR-X1800H'],
  'receiver|Marantz': ['Cinema 50', 'Cinema 60', 'NR1711', 'SR5015'],
  'receiver|Yamaha': ['RX-V6A', 'RX-V4A', 'RX-A4A', 'RX-A6A'],
  'receiver|Onkyo': ['TX-NR6100', 'TX-NR7100', 'TX-SR494'],
  'receiver|Pioneer': ['VSX-LX305', 'VSX-835', 'VSX-534'],
  'receiver|Sony': ['STR-DN1080', 'STR-AN1000', 'STR-DH790'],
  'stb|Dish': ['Hopper 3', 'Joey', 'Wally'],
  'stb|Sky': ['Sky Q', 'Sky+ HD', 'Sky Glass'],
  'stb|Cisco': ['DCX3600', 'DCX3400', 'ISB7005'],
  'stb|Motorola': ['VIP1200', 'DCT2000', 'DCH6416'],
  'stb|Arris': ['VIP1113', 'DCX3200', 'XG1v4'],
  'stb|Humax': ['HD Nano', 'HDR-1100S', 'HM9100'],
  'stb|Strong': ['SRT 8209', 'SRT 7007', 'SRT 2402'],
  'stb|Starsat': ['SR-X97', 'SR-X980', 'SR-2090'],
  'projector|Epson': ['EH-TW7100', 'EH-TW5700', 'EB-W49', 'Home Cinema 3800'],
  'projector|BenQ': ['TK700', 'HT2060', 'W1800', 'GS50'],
  'projector|Optoma': ['UHD35', 'HD146X', 'GT1080HDR'],
  'projector|ViewSonic': ['PX701-4K', 'PX747-4K', 'M1+'],
  'projector|Sony': ['VPL-XW5000', 'VPL-VW290ES', 'VPL-HW65ES'],
  'projector|Xiaomi': ['Mi Smart Projector 2', 'Mi Laser Projector', 'Redmi Projector'],
  'streamer|Apple TV': ['Apple TV 4K (3rd gen)', 'Apple TV 4K (2nd gen)', 'Apple TV HD'],
  'streamer|Roku': ['Streaming Stick 4K', 'Ultra', 'Express', 'Premiere'],
  'streamer|Amazon Fire TV': ['Fire TV Stick 4K', 'Fire TV Stick Lite', 'Fire TV Cube'],
  'streamer|Google Chromecast': ['Chromecast with Google TV', 'Chromecast 3rd gen', 'Google TV Streamer'],
  'streamer|Nvidia Shield': ['Shield TV Pro', 'Shield TV'],
  'streamer|Xiaomi Mi Box': ['Mi Box S', 'Mi Box 4K', 'TV Stick 4K'],
  'light|Philips Hue': ['White Ambiance', 'Color Ambiance', 'Lightstrip Plus', 'Go'],
  'light|IKEA Tradfri': ['E27 bulb', 'GU10 bulb', 'LED driver'],
  'light|Yeelight': ['Color Bulb 1S', 'LED Strip 1S', 'Ceiling Light'],
  'light|LIFX': ['Color A19', 'Mini', 'Beam', 'Lightstrip'],
  'light|Nanoleaf': ['Shapes', 'Lines', 'Essentials', 'Canvas'],
  'light|TP-Link Kasa': ['KL130', 'KL125', 'KL430'],
  'vacuum|Roborock': ['S8 Pro Ultra', 'S7 MaxV', 'Q Revo', 'E5'],
  'vacuum|iRobot Roomba': ['j7+', 's9+', 'i3', 'Combo j7'],
  'vacuum|Xiaomi': ['Robot Vacuum S10', 'Robot Vacuum X10', 'Mi Robot Vacuum-Mop 2'],
  'vacuum|Ecovacs': ['Deebot X2 Omni', 'Deebot T20', 'Deebot N8'],
  'vacuum|Dreame': ['L20 Ultra', 'L10s Ultra', 'D9 Max'],
  'purifier|Dyson': ['Purifier Cool TP07', 'Purifier Cool TP04', 'Pure Hot+Cool HP04'],
  'purifier|Xiaomi': ['Air Purifier 4', 'Air Purifier 4 Pro', 'Air Purifier 3H'],
  'purifier|Philips': ['AC1715', 'AC2887', 'AC3033'],
  'purifier|Levoit': ['Core 300S', 'Core 400S', 'Vital 200S'],
  'purifier|Coway': ['Airmega 400', 'AP-1512HH'],
  'lock|Yale': ['Linus', 'Conexis L1', 'Assure Lock 2'],
  'lock|Aqara': ['U100', 'U200', 'N200'],
  'lock|Xiaomi': ['Smart Door Lock 1S', 'Smart Door Lock E10'],
  'lock|Samsung': ['SHP-DP609', 'SHS-P718'],
  'lock|August': ['Wi-Fi Smart Lock', 'Smart Lock Pro'],
  'lock|Nuki': ['Smart Lock 3.0 Pro', 'Smart Lock 4.0'],
  'curtain|Aqara': ['Curtain Driver E1', 'Roller Shade Driver E1'],
  'curtain|Somfy': ['Sonesse 30', 'Glydea', 'Tahoma'],
  'curtain|Dooya': ['DT82TV', 'KT82TN'],
  'camera|Hikvision': ['DS-2CD2143G2-I', 'DS-2CE72DF0T', 'ColorVu'],
  'camera|Dahua': ['IPC-HFW2431S', 'HAC-HFW1200', 'Imou Ranger'],
  'camera|Ezviz': ['C6N', 'C3N', 'H8c', 'BC1'],
  'camera|Reolink': ['RLC-510A', 'RLC-811A', 'Argus 3 Pro'],
  'camera|TP-Link Tapo': ['C200', 'C210', 'C310', 'C500'],
  'washer|Samsung': ['WW90T', 'Bespoke AI', 'EcoBubble'],
  'washer|LG': ['F4V', 'TurboWash', 'AI DD'],
  'washer|Bosch': ['Serie 4', 'Serie 6', 'Serie 8'],
  'fridge|Samsung': ['Bespoke', 'Family Hub', 'RT38'],
  'fridge|LG': ['InstaView', 'GC-B', 'Door-in-Door'],
  'console|PlayStation': ['PS5', 'PS5 Slim', 'PS5 Pro', 'PS4 Pro'],
  'console|Xbox': ['Series X', 'Series S', 'One X'],
  'console|Nintendo Switch': ['Switch OLED', 'Switch', 'Switch Lite'],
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

// ===== Rooms =====
const roomIds = ['living', 'bedroom', 'kitchen', 'office', 'other'];

IconData roomIcon(String r) => const {
      'living': Icons.weekend,
      'bedroom': Icons.bed,
      'kitchen': Icons.kitchen,
      'office': Icons.computer,
      'other': Icons.meeting_room,
    }[r] ??
    Icons.meeting_room;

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
  String id, name, type, brand, model, ver, profile, room;
  List<CustomBtn> custom;
  Dev(this.id, this.name, this.type, this.brand, this.model, this.ver, this.profile,
      [List<CustomBtn>? c, this.room = 'living'])
      : custom = c ?? [];
  Map<String, dynamic> toJson() => {
        'id': id, 'name': name, 'type': type, 'brand': brand, 'model': model, 'ver': ver,
        'profile': profile, 'room': room, 'custom': custom.map((e) => e.toJson()).toList(),
      };
  factory Dev.fromJson(Map<String, dynamic> j) => Dev(
        j['id'], j['name'], j['type'] ?? 'tv', j['brand'] ?? '', j['model'] ?? '', j['ver'] ?? '',
        j['profile'] ?? 'custom',
        ((j['custom'] ?? []) as List).map((e) => CustomBtn.fromJson(Map<String, dynamic>.from(e))).toList(),
        j['room'] ?? 'living',
      );
}

class AppState extends ChangeNotifier {
  String lang = 'ar', shape = 'round';
  int bg = 0, accent = 0;
  double dim = .35, icon = 72, btn = 60, ok = 120;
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

  List<Dev> devs = [];

  String t(String k) => strings[lang]![k] ?? k;
  Color get accentColor => accents[accent];
  double radius(double size) =>
      shape == 'circle' ? size / 2 : shape == 'square' ? 8 : size * .26;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('state');
    if (raw == null) return;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      lang = j['lang'] ?? lang;
      shape = j['shape'] ?? shape;
      bg = j['bg'] ?? bg;
      accent = j['accent'] ?? accent;
      dim = (j['dim'] ?? dim).toDouble();
      icon = (j['icon'] ?? icon).toDouble();
      btn = (j['btn'] ?? btn).toDouble();
      ok = (j['ok'] ?? ok).toDouble();
      showVer = j['showVer'] ?? showVer;
      sel = j['sel'];
      haUrl = j['haUrl'] ?? '';
      haToken = j['haToken'] ?? '';
      if (j['devs'] != null) {
        devs = (j['devs'] as List).map((e) => Dev.fromJson(Map<String, dynamic>.from(e))).toList();
      }
    } catch (_) {}
    devs.removeWhere((d) => (d.id == '1' || d.id == '2' || d.id == '3') && d.custom.isEmpty);
    if (sel != null && !devs.any((d) => d.id == sel)) sel = null;
    notifyListeners();
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'state',
        jsonEncode({
          'lang': lang, 'shape': shape, 'bg': bg, 'accent': accent, 'dim': dim,
          'icon': icon, 'btn': btn, 'ok': ok, 'showVer': showVer, 'sel': sel, 'haUrl': haUrl, 'haToken': haToken,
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
            textDirection: app.lang == 'ar' ? TextDirection.rtl : TextDirection.ltr,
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
  Widget build(BuildContext context) => ListenableBuilder(listenable: app, builder: (c, _) => body(c));

  Widget body(BuildContext context) {
    final g = bgGradients[app.bg];
    final pages = [
      DevicesPage(onOpen: () => setState(() => tab = 1)),
      RemotePage(),
      SettingsPage(),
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
        child: PopScope(
          canPop: tab == 0,
          onPopInvoked: (didPop) {
            if (!didPop) setState(() => tab = 0);
          },
          child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            automaticallyImplyLeading: false,
            toolbarHeight: 44,
            leadingWidth: 44,
            titleSpacing: tab == 0 ? 16 : 0,
            leading: tab == 0
                ? null
                : IconButton(
                    tooltip: app.t('back'),
                    iconSize: 20,
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_back),
                    onPressed: () => setState(() => tab = 0),
                  ),
            title: Text(app.t('app'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
            actions: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity(horizontal: -3, vertical: -3),
                    padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
                    textStyle: WidgetStatePropertyAll(TextStyle(fontSize: 12)),
                  ),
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
              NavigationDestination(icon: const Icon(Icons.home_outlined), label: app.t('devices')),
              NavigationDestination(icon: const Icon(Icons.settings_remote), label: app.t('remote')),
              NavigationDestination(icon: const Icon(Icons.tune), label: app.t('settings')),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

Widget glass({required Widget child, EdgeInsets? pad, VoidCallback? onTap, VoidCallback? onLongPress, Color? tint}) {
  final r = BorderRadius.circular(app.shape == 'square' ? 10 : 22);
  return Material(
    color: tint == null ? Colors.black.withOpacity(.35) : Color.alphaBlend(tint.withOpacity(.16), Colors.black.withOpacity(.4)),
    shape: RoundedRectangleBorder(
        borderRadius: r, side: BorderSide(color: tint == null ? Colors.white24 : tint.withOpacity(.5))),
    child: InkWell(
      borderRadius: r,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(padding: pad ?? const EdgeInsets.all(14), child: child),
    ),
  );
}

Widget typeBadge(TypeInfo ti, double size) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [ti.color, ti.color.withOpacity(.55)]),
        borderRadius: BorderRadius.circular(app.radius(size)),
        boxShadow: [BoxShadow(color: ti.color.withOpacity(.45), blurRadius: 14, offset: const Offset(0, 5))],
      ),
      child: Icon(ti.icon, size: size * .52, color: Colors.white),
    );

// ===== Devices page =====
class DevicesPage extends StatefulWidget {
  final VoidCallback onOpen;
  const DevicesPage({super.key, required this.onOpen});
  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  String filter = 'all';

  @override
  Widget build(BuildContext context) {
    final usedRooms = roomIds.where((r) => app.devs.any((d) => d.room == r)).toList();
    final list = app.devs.where((d) => filter == 'all' || d.room == filter).toList();
    final w = app.icon + 110;
    final cw = (MediaQuery.of(context).size.width - 32 - 12) / 2;
    final bs = app.icon > cw * .5 ? cw * .5 : app.icon;
    return ListView(padding: const EdgeInsets.all(16), children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(app.t('hello'), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800)),
            Text('${app.devs.length + app.haEntities.length} ${app.t('count')}',
                style: const TextStyle(color: Colors.white70)),
          ]),
        ),
        IconButton.filled(
          onPressed: () => addDeviceSheet(context),
          iconSize: 28,
          tooltip: app.t('add'),
          icon: const Icon(Icons.add),
        ),
      ]),
      const SizedBox(height: 16),
      if (usedRooms.isNotEmpty)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: ChoiceChip(
                label: Text(app.t('allRooms')),
                selected: filter == 'all',
                onSelected: (_) => setState(() => filter = 'all'),
              ),
            ),
            for (final r in usedRooms)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: ChoiceChip(
                  avatar: Icon(roomIcon(r), size: 18),
                  label: Text(app.t('r_$r')),
                  selected: filter == r,
                  onSelected: (_) => setState(() => filter = r),
                ),
              ),
          ]),
        ),
      const SizedBox(height: 8),
      if (app.devs.isEmpty)
        glass(
          pad: const EdgeInsets.all(28),
          child: Column(children: [
            const Icon(Icons.devices_other, size: 52, color: Colors.white54),
            const SizedBox(height: 12),
            Text(app.t('none'), textAlign: TextAlign.center),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => addDeviceSheet(context),
              icon: const Icon(Icons.add),
              label: Text(app.t('add')),
            ),
          ]),
        ),
      for (final r in roomIds)
        if (list.any((d) => d.room == r)) ...[
          Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 10),
            child: Row(children: [
              Icon(roomIcon(r), size: 20, color: Colors.white70),
              const SizedBox(width: 8),
              Text(app.t('r_$r'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
              const SizedBox(width: 8),
              Text('${list.where((d) => d.room == r).length}', style: const TextStyle(color: Colors.white54)),
            ]),
          ),
          Wrap(spacing: 12, runSpacing: 12, children: [
            for (final d in list.where((d) => d.room == r))
              SizedBox(
                width: cw,
                child: glass(
                  tint: typeOf(d.type).color,
                  onTap: () {
                    app.change(() => app.sel = d.id);
                    widget.onOpen();
                  },
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      typeBadge(typeOf(d.type), bs),
                      const Spacer(),
                      if (Resolver(d).frame('power') != null)
                        IconButton.filledTonal(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => sendIrFrame(context, Resolver(d).frame('power'), 'power'),
                          icon: const Icon(Icons.power_settings_new, color: Color(0xFFFF6B6B)),
                        ),
                    ]),
                    const SizedBox(height: 12),
                    Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
                    const SizedBox(height: 2),
                    Text(d.brand.isEmpty ? app.t('t_${d.type}') : '${app.t('t_${d.type}')} · ${d.brand}',
                        maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: typeOf(d.type).color)),
                    if (app.showVer && (d.model.isNotEmpty || d.ver.isNotEmpty))
                      Text([d.model, d.ver].where((e) => e.isNotEmpty).join(' · '),
                          maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5, color: Colors.white54)),
                  ]),
                ),
              ),
          ]),
        ],
      if (app.haEntities.isNotEmpty) ...[
        const SizedBox(height: 22),
        const Text('Home Assistant', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        const SizedBox(height: 10),
        Wrap(spacing: 12, runSpacing: 12, children: [
          for (final e in app.haEntities)
            SizedBox(
              width: w,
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

  void addDeviceSheet(BuildContext context) {
    var type = 'tv';
    var room = 'living';
    String? brand;
    final other = TextEditingController(),
        model = TextEditingController(),
        ver = TextEditingController(),
        name = TextEditingController();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          final ti = typeOf(type);
          final brandItems = <String>{...ti.brands, app.t('brandOther')}.toList();
          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(app.t('add'), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 12),
                Text(app.t('pickType'), style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final x in typeInfos)
                    ChoiceChip(
                      avatar: Icon(x.icon, size: 18, color: x.color),
                      label: Text(app.t('t_${x.id}')),
                      selected: type == x.id,
                      onSelected: (_) => set(() {
                        type = x.id;
                        brand = null;
                      }),
                    ),
                ]),
                const SizedBox(height: 12),
                Text(app.t('room'), style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final r in roomIds)
                    ChoiceChip(
                      avatar: Icon(roomIcon(r), size: 18),
                      label: Text(app.t('r_$r')),
                      selected: room == r,
                      onSelected: (_) => set(() => room = r),
                    ),
                ]),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  value: brand,
                  isExpanded: true,
                  menuMaxHeight: 320,
                  decoration: InputDecoration(labelText: app.t('pickBrand')),
                  items: [for (final b in brandItems) DropdownMenuItem(value: b, child: Text(b))],
                  onChanged: (v) => set(() => brand = v),
                ),
                if (brand == app.t('brandOther') || ti.brands.isEmpty)
                  TextField(controller: other, decoration: InputDecoration(labelText: app.t('brand'))),
                TextField(controller: model, decoration: InputDecoration(labelText: app.t('model'))),
                if ((modelCatalog['$type|${brand ?? ''}'] ?? const <String>[]).isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(app.t('suggested'), style: const TextStyle(fontSize: 12, color: Colors.white60)),
                  const SizedBox(height: 4),
                  Wrap(spacing: 6, children: [
                    for (final m in modelCatalog['$type|${brand ?? ''}']!)
                      ActionChip(
                        label: Text(m, style: const TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => set(() => model.text = m),
                      ),
                  ]),
                ],
                TextField(controller: ver, decoration: InputDecoration(labelText: app.t('version'))),
                TextField(controller: name, decoration: InputDecoration(labelText: app.t('name'))),
                const SizedBox(height: 14),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(onPressed: () => Navigator.pop(c), child: Text(app.t('cancel'))),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      final b = (brand == app.t('brandOther') || ti.brands.isEmpty)
                          ? other.text.trim()
                          : (brand ?? '');
                      final nm = name.text.trim().isEmpty
                          ? '$b ${app.t('t_$type')}'.trim()
                          : name.text.trim();
                      final id = DateTime.now().millisecondsSinceEpoch.toString();
                      app.change(() {
                        app.devs.add(Dev(id, nm, type, b, model.text.trim(), ver.text.trim(), pickProfile(type, b), null, room));
                        app.sel = id;
                      });
                      Navigator.pop(c);
                    },
                    child: Text(app.t('save')),
                  ),
                ]),
              ]),
            ),
          );
        },
      ),
    );
  }
}

// ===== Online IR code browser (Flipper-IRDB) =====
const irdbRepo = 'Lucaslhm/Flipper-IRDB';

class IrdbBrowser extends StatefulWidget {
  final void Function(List<CustomBtn>) onPick;
  const IrdbBrowser({super.key, required this.onPick});
  @override
  State<IrdbBrowser> createState() => _IrdbBrowserState();
}

class _IrdbBrowserState extends State<IrdbBrowser> {
  final List<String> path = [];
  List<Map<String, dynamic>> items = [];
  bool loading = true;
  String? err;
  String q = '';

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      err = null;
      q = '';
    });
    try {
      final p = path.map(Uri.encodeComponent).join('/');
      final url = 'https://api.github.com/repos/$irdbRepo/contents${p.isEmpty ? '' : '/$p'}';
      final l = jsonDecode(await httpGet(url)) as List;
      items = l
          .map((e) => Map<String, dynamic>.from(e))
          .where((e) => e['type'] == 'dir' || (e['name'] as String).endsWith('.ir'))
          .toList();
      items.sort((a, b) {
        if (a['type'] != b['type']) return a['type'] == 'dir' ? -1 : 1;
        return (a['name'] as String).toLowerCase().compareTo((b['name'] as String).toLowerCase());
      });
    } catch (x) {
      err = x.toString();
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> pick(Map<String, dynamic> f) async {
    setState(() {
      loading = true;
      err = null;
    });
    try {
      final b = parseIr(await httpGet(f['download_url'] as String));
      if (!mounted) return;
      if (b.isEmpty) {
        setState(() {
          loading = false;
          err = app.t('noButtons');
        });
        return;
      }
      widget.onPick(b);
      Navigator.pop(context);
    } catch (x) {
      if (mounted) {
        setState(() {
          loading = false;
          err = x.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = items
        .where((e) => q.isEmpty || (e['name'] as String).toLowerCase().contains(q.toLowerCase()))
        .toList();
    return SizedBox(
      height: MediaQuery.of(context).size.height * .82,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            if (path.isNotEmpty)
              IconButton(
                onPressed: () {
                  path.removeLast();
                  load();
                },
                icon: const Icon(Icons.arrow_back),
              ),
            Expanded(
              child: Text(path.isEmpty ? app.t('irdb') : path.join(' / '),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
            ),
          ]),
          if (path.isEmpty)
            Text(app.t('irdbHelp'), style: const TextStyle(fontSize: 12, color: Colors.white60)),
          TextField(
            decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: app.t('search')),
            onChanged: (v) => setState(() => q = v),
          ),
          if (err != null)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text(err!, style: const TextStyle(color: Colors.redAccent, fontSize: 12))),
          const SizedBox(height: 6),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    itemCount: shown.length,
                    itemBuilder: (c, i) {
                      final e = shown[i];
                      final dir = e['type'] == 'dir';
                      return ListTile(
                        dense: true,
                        leading: Icon(dir ? Icons.folder : Icons.settings_remote),
                        title: Text((e['name'] as String).replaceAll('.ir', '')),
                        onTap: () {
                          if (dir) {
                            path.add(e['name'] as String);
                            load();
                          } else {
                            pick(e);
                          }
                        },
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}

// ===== Remote page =====
const slotAliases = <String, List<String>>{
  'power': ['power', 'pwr', 'onoff', 'standby', 'powertoggle', 'poweron', 'on', 'off'],
  'mute': ['mute', 'muting', 'mutetoggle'],
  'input': ['input', 'source', 'tv/av', 'tvav', 'av', 'inputsource', 'inputselect'],
  'back': ['back', 'return', 'exit'],
  'home': ['home'],
  'menu': ['menu', 'settings', 'setup'],
  'up': ['up', 'arrowup', 'navup', 'cursorup'],
  'down': ['down', 'arrowdown', 'navdown', 'cursordown'],
  'left': ['left', 'arrowleft', 'navleft', 'cursorleft'],
  'right': ['right', 'arrowright', 'navright', 'cursorright'],
  'ok': ['ok', 'enter', 'select', 'center', 'confirm'],
  'chUp': ['ch+', 'chup', 'channelup', 'channel+', 'chnext', 'pageup', 'ch^'],
  'chDown': ['ch-', 'chdown', 'channeldown', 'channel-', 'chprev', 'pagedown'],
  'volUp': ['vol+', 'volup', 'volumeup', 'volume+', 'vol^'],
  'volDown': ['vol-', 'voldown', 'volumedown', 'volume-'],
  'last': ['last', 'recall', 'prevch', 'swap', 'lastchannel'],
  'rew': ['rew', 'rewind', 'rw', 'prev', 'previous', 'fastrewind'],
  'pp': ['pause', 'play', 'playpause', 'play/pause'],
  'stop': ['stop'],
  'ff': ['ff', 'fwd', 'forward', 'fastforward', 'next'],
};

const remoteKeys = [
  'power', 'mute', 'input', 'back', 'home', 'menu', 'up', 'down', 'left', 'right', 'ok',
  'chUp', 'chDown', 'volUp', 'volDown', 'last', 'rew', 'pp', 'stop', 'ff',
  'd0', 'd1', 'd2', 'd3', 'd4', 'd5', 'd6', 'd7', 'd8', 'd9',
];

String _norm(String s) => s.toLowerCase().replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), '');

class Resolver {
  final Dev d;
  final IrProfile p;
  final Set<CustomBtn> used = {};
  Resolver(this.d) : p = profileById(d.profile);

  IrFrame? frame(String key) {
    final f = p.frame(key);
    if (f != null) return f;
    final raw = slotAliases[key] ?? (key.startsWith('d') ? [key.substring(1)] : [key]);
    final al = raw.map(_norm).toSet();
    for (final c in d.custom) {
      if (al.contains(_norm(c.label))) {
        used.add(c);
        return c.frame();
      }
    }
    return null;
  }
}

Future<void> sendIrFrame(BuildContext c, IrFrame? f, String key) async {
  final m = ScaffoldMessenger.of(c);
  m.hideCurrentSnackBar();
  HapticFeedback.lightImpact();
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

void renameDevice(BuildContext context, Dev d) {
  final name = TextEditingController(text: d.name);
  showDialog(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(app.t('rename')),
      content: TextField(
        controller: name,
        autofocus: true,
        decoration: InputDecoration(labelText: app.t('name')),
        onSubmitted: (_) {
          if (name.text.trim().isNotEmpty) app.change(() => d.name = name.text.trim());
          Navigator.pop(c);
        },
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(app.t('cancel'))),
        FilledButton(
          onPressed: () {
            if (name.text.trim().isNotEmpty) app.change(() => d.name = name.text.trim());
            Navigator.pop(c);
          },
          child: Text(app.t('save')),
        ),
      ],
    ),
  );
}

void editDevice(BuildContext context, Dev d) {
  final name = TextEditingController(text: d.name);
  final brand = TextEditingController(text: d.brand);
  final model = TextEditingController(text: d.model);
  final ver = TextEditingController(text: d.ver);
  var room = d.room;
  showDialog(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(app.t('edit')),
      content: StatefulBuilder(builder: (c, set) => SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: InputDecoration(labelText: app.t('name'))),
          DropdownButtonFormField<String>(
            value: room,
            decoration: InputDecoration(labelText: app.t('room')),
            items: [for (final r in roomIds) DropdownMenuItem(value: r, child: Text(app.t('r_$r')))],
            onChanged: (v) => set(() => room = v ?? room),
          ),
          TextField(controller: brand, decoration: InputDecoration(labelText: app.t('brand'))),
          TextField(controller: model, decoration: InputDecoration(labelText: app.t('model'))),
          TextField(controller: ver, decoration: InputDecoration(labelText: app.t('version'))),
        ]),
      )),
      actions: [
        TextButton(
          onPressed: () {
            app.change(() {
              app.devs.remove(d);
              if (app.sel == d.id) app.sel = null;
            });
            Navigator.pop(c);
          },
          child: Text(app.t('delete'), style: const TextStyle(color: Colors.redAccent)),
        ),
        TextButton(onPressed: () => Navigator.pop(c), child: Text(app.t('cancel'))),
        FilledButton(
          onPressed: () {
            app.change(() {
              if (name.text.trim().isNotEmpty) d.name = name.text.trim();
              d.brand = brand.text.trim();
              d.model = model.text.trim();
              d.ver = ver.text.trim();
              d.room = room;
            });
            Navigator.pop(c);
          },
          child: Text(app.t('save')),
        ),
      ],
    ),
  );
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

class RemotePage extends StatelessWidget {
  const RemotePage({super.key});

  Future<void> sendFrame(BuildContext c, IrFrame? f, String key) => sendIrFrame(c, f, key);

  @override
  Widget build(BuildContext context) {
    if (app.devs.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(app.t('none'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
        ),
      );
    }
    final d = app.devs.firstWhere((x) => x.id == app.sel, orElse: () => app.devs.first);
    final p = profileById(d.profile);
    final ti = typeOf(d.type);
    final r = Resolver(d);
    final fr = <String, IrFrame?>{for (final k in remoteKeys) k: r.frame(k)};
    final hasAny = fr.values.any((f) => f != null);
    final others = d.custom.where((c) => !r.used.contains(c)).toList();

    final s = app.btn * 1.1;
    final avail = MediaQuery.of(context).size.width - 32 - 40;
    final maxD = avail < 200 ? 200.0 : avail;
    final padD = (app.ok * 2.2).clamp(180.0, maxD).toDouble();
    final okc = app.ok.clamp(60.0, padD * .5).toDouble();
    const ink = Color(0xFF3A3A3A);
    const off = Color(0xFFBDBDBD);
    const red = Color(0xFFE5484D);
    const shadow = [BoxShadow(color: Color(0x22000000), blurRadius: 14, offset: Offset(0, 5))];
    final br = BorderRadius.circular(app.shape == 'square' ? 14 : s / 2);

    Widget icon(IconData i, String k, {Color? color, double? size}) =>
        Icon(i, size: size ?? s * .42, color: color ?? ink);

    Widget white(Widget child, String k, String label, {double? w, double? h, VoidCallback? tap, Color? bg}) => Opacity(
          opacity: (tap == null && fr[k] == null) ? .35 : 1,
          child: Container(
            width: w ?? s,
            height: h ?? s,
            decoration: BoxDecoration(
              color: bg ?? Colors.white,
              borderRadius: br,
              boxShadow: [BoxShadow(color: (bg ?? Colors.black).withOpacity(bg == null ? .13 : .4), blurRadius: 14, offset: const Offset(0, 5))],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: br,
                onTap: tap ?? () => sendFrame(context, fr[k], label),
                child: Center(child: child),
              ),
            ),
          ),
        );

    Widget b(IconData i, String k, String label, {required Color bg}) =>
        white(icon(i, k, color: Colors.white), k, label, bg: bg);

    Widget pill(String label, String kUp, String kDown, Color c) {
      final half = Radius.circular(s / 2);
      return Container(
        width: s,
        height: s * 2.4,
        decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(s / 2), boxShadow: [BoxShadow(color: c.withOpacity(.4), blurRadius: 14, offset: const Offset(0, 5))]),
        child: Material(
          color: Colors.transparent,
          child: Column(children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.vertical(top: half),
                onTap: () => sendFrame(context, fr[kUp], '$label+'),
                child: Center(child: Opacity(opacity: fr[kUp] == null ? .4 : 1, child: icon(Icons.add, kUp, color: Colors.white))),
              ),
            ),
            Text(label, style: TextStyle(fontWeight: FontWeight.w800, fontSize: s * .26, color: Colors.white)),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.vertical(bottom: half),
                onTap: () => sendFrame(context, fr[kDown], '$label-'),
                child: Center(child: Opacity(opacity: fr[kDown] == null ? .4 : 1, child: icon(Icons.remove, kDown, color: Colors.white))),
              ),
            ),
          ]),
        ),
      );
    }

    Widget arrow(IconData i, String k, Alignment al) => Align(
          alignment: al,
          child: Padding(
            padding: EdgeInsets.all(padD * .04),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => sendFrame(context, fr[k], k),
              child: SizedBox(
                width: okc * .5,
                height: okc * .5,
                child: Opacity(opacity: fr[k] == null ? .35 : 1, child: Icon(i, size: okc * .4, color: ti.color)),
              ),
            ),
          ),
        );

    final dpad = Container(
      width: padD,
      height: padD,
      decoration: BoxDecoration(color: Color.alphaBlend(ti.color.withOpacity(.14), Colors.white), shape: BoxShape.circle, boxShadow: [BoxShadow(color: ti.color.withOpacity(.3), blurRadius: 18, offset: const Offset(0, 6))]),
      child: Stack(children: [
        arrow(Icons.keyboard_arrow_up, 'up', Alignment.topCenter),
        arrow(Icons.keyboard_arrow_down, 'down', Alignment.bottomCenter),
        arrow(Icons.keyboard_arrow_left, 'left', Alignment.centerLeft),
        arrow(Icons.keyboard_arrow_right, 'right', Alignment.centerRight),
        Center(
          child: Container(
            width: okc,
            height: okc,
            decoration: BoxDecoration(color: ti.color, shape: BoxShape.circle, boxShadow: [BoxShadow(color: ti.color.withOpacity(.5), blurRadius: 14, offset: const Offset(0, 4))]),
            child: Material(
              color: Colors.transparent,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => sendFrame(context, fr['ok'], 'ok'),
                child: Center(
                  child: Text('OK',
                      style: TextStyle(
                          fontSize: okc * .3,
                          fontWeight: FontWeight.w900,
                          color: fr['ok'] == null ? Colors.white54 : Colors.white)),
                ),
              ),
            ),
          ),
        ),
      ]),
    );

    void numbers() => showModalBottomSheet(
          context: context,
          builder: (c) => Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(app.t('numbers'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
                for (final n in [1, 2, 3, 4, 5, 6, 7, 8, 9, 0])
                  FilledButton.tonal(
                    onPressed: () => sendFrame(context, fr['d$n'], '$n'),
                    style: FilledButton.styleFrom(minimumSize: const Size(72, 56)),
                    child: Text('$n', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                  ),
              ]),
            ]),
          ),
        );

    Widget otherBtn(CustomBtn cb) {
      final ic = iconFor(cb.label);
      final f = cb.frame();
      return GestureDetector(
        onLongPress: () => app.change(() => d.custom.remove(cb)),
        child: Tooltip(
          message: cb.label,
          child: Container(
            width: ic != null ? s : null,
            height: s,
            constraints: BoxConstraints(minWidth: s),
            decoration: BoxDecoration(color: Colors.white, borderRadius: br, boxShadow: shadow),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: br,
                onTap: () => sendFrame(context, f, cb.label),
                child: Center(
                  widthFactor: ic != null ? null : 1,
                  child: ic != null
                      ? Icon(ic, size: s * .42, color: ic == Icons.power_settings_new ? red : ink)
                      : Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Text(cb.label,
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: ink)),
                        ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget chip(IconData i, String t) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(20)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(i, size: 14, color: Colors.white70),
            const SizedBox(width: 6),
            Text(t, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12.5)),
          ]),
        );

    final panel = (hasAny || others.isNotEmpty)
        ? Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: Color.alphaBlend(ti.color.withOpacity(.1), const Color(0xFFF6F6F6)), borderRadius: BorderRadius.circular(32)),
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Column(children: [
                if (hasAny) ...[
                  Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    b(Icons.volume_off, 'mute', 'mute', bg: const Color(0xFFFF9F43)),
                    b(Icons.power_settings_new, 'power', 'power', bg: red),
                    b(Icons.login, 'input', 'input', bg: const Color(0xFF4C8DFF)),
                  ]),
                  const SizedBox(height: 18),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                    b(Icons.arrow_back, 'back', 'back', bg: const Color(0xFF1ABC9C)),
                    b(Icons.home_outlined, 'home', 'home', bg: const Color(0xFF8B5CF6)),
                    b(Icons.menu, 'menu', 'menu', bg: const Color(0xFFF472B6)),
                  ]),
                  const SizedBox(height: 22),
                  dpad,
                  const SizedBox(height: 22),
                  Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, crossAxisAlignment: CrossAxisAlignment.center, children: [
                    pill('CH', 'chUp', 'chDown', const Color(0xFFA78BFA)),
                    Column(children: [
                      b(Icons.swap_horiz, 'last', 'last', bg: const Color(0xFFFACC15)),
                      SizedBox(height: s * .4),
                      white(
                        Text('123', style: TextStyle(fontWeight: FontWeight.w800, fontSize: s * .3, color: Colors.white)),
                        'd1',
                        '123',
                        tap: numbers,
                        bg: const Color(0xFF6366F1),
                      ),
                    ]),
                    pill('VOL', 'volUp', 'volDown', const Color(0xFF2DD4A7)),
                  ]),
                  const SizedBox(height: 22),
                  Container(
                    height: s * 1.15,
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(s), boxShadow: shadow),
                    child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                      for (var n = 0; n < 4; n++)
                        InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => sendFrame(context, fr[['rew', 'pp', 'stop', 'ff'][n]], ['rew', 'pp', 'stop', 'ff'][n]),
                          child: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Opacity(
                              opacity: fr[['rew', 'pp', 'stop', 'ff'][n]] == null ? .35 : 1,
                              child: icon([Icons.fast_rewind, Icons.pause, Icons.stop, Icons.fast_forward][n], ['rew', 'pp', 'stop', 'ff'][n],
                                  color: const [Color(0xFF4C8DFF), Color(0xFFFF9F43), Color(0xFFE5484D), Color(0xFF2DD4A7)][n]),
                            ),
                          ),
                        ),
                    ]),
                  ),
                ],
                if (others.isNotEmpty) ...[
                  if (hasAny) const SizedBox(height: 26),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text('${app.t('otherBtns')} (${others.length})',
                        style: const TextStyle(fontWeight: FontWeight.w800, color: ink)),
                  ),
                  const SizedBox(height: 10),
                  Wrap(spacing: 12, runSpacing: 12, alignment: WrapAlignment.center, children: [
                    for (final cb in others) otherBtn(cb),
                  ]),
                  const SizedBox(height: 8),
                  Text(app.t('customHelp'), style: const TextStyle(fontSize: 11.5, color: Colors.black45)),
                ],
              ]),
            ),
          )
        : glass(child: Text(app.t('noCodesHint'), textAlign: TextAlign.center));

    return ListView(padding: const EdgeInsets.all(16), children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final x in app.devs)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: ChoiceChip(
                avatar: Icon(typeOf(x.type).icon, size: 18, color: typeOf(x.type).color),
                label: Text(x.name),
                selected: x.id == d.id,
                onSelected: (_) => app.change(() => app.sel = x.id),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      panel,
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
                    border: Border.all(color: app.bg == i ? app.accentColor : Colors.white24, width: 3),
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
          title('${app.t('okSize')}: ${app.ok.round()}'),
          Slider(value: app.ok, min: 70, max: 170, onChanged: (v) => app.change(() => app.ok = v)),
          title(app.t('shape')),
          SegmentedButton<String>(
            segments: [
              for (final s in ['round', 'circle', 'square']) ButtonSegment(value: s, label: Text(app.t(s))),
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
      HaSettings(),
      const SizedBox(height: 12),
      if (app.devs.isNotEmpty) ...[
        Builder(builder: (context) {
          final d = app.devs.firstWhere((x) => x.id == app.sel, orElse: () => app.devs.first);
          return glass(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              title('${app.t('irSetup')}: ${d.name}'),
              Wrap(spacing: 10, runSpacing: 10, children: [
                FilledButton.icon(
                  onPressed: () => showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => IrdbBrowser(onPick: (btns) {
                      app.change(() => d.custom.addAll(btns));
                      ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(app.t('loaded').replaceAll('%n', '${btns.length}'))));
                    }),
                  ),
                  icon: const Icon(Icons.cloud_download),
                  label: Text(app.t('irdb')),
                ),
                OutlinedButton.icon(
                  onPressed: () => addCustomDialog(context, d),
                  icon: const Icon(Icons.add),
                  label: Text(app.t('addBtn')),
                ),
                if (d.custom.isNotEmpty)
                  TextButton(
                    onPressed: () => app.change(() => d.custom.clear()),
                    child: Text('${app.t('clear')} (${d.custom.length})'),
                  ),
              ]),
              const SizedBox(height: 8),
              Text(app.t('irNote'), style: const TextStyle(fontSize: 11.5, color: Colors.white60)),
            ]),
          );
        }),
        const SizedBox(height: 12),
      ],
      glass(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          title(app.t('manageDevices')),
          if (app.devs.isEmpty)
            Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(app.t('none'), style: const TextStyle(color: Colors.white60))),
          for (final d in app.devs)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: typeBadge(typeOf(d.type), 40),
              title: Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text('${app.t('r_${d.room}')}${d.brand.isEmpty ? '' : ' · ${d.brand}'}', maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: const Icon(Icons.edit_outlined),
              onTap: () => editDevice(context, d),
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

// END OF FILE
