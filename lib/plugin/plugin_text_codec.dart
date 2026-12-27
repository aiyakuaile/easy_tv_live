/// hg.codec.decodeText 的字符集解码：GBK/GB2312/GB18030（按 GBK 表近似）、
/// Big5、Shift_JIS、EUC-KR、UTF-8、Latin1、UTF-16LE/BE。
/// 未知字符集回退 UTF-8 容错解码。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'big5_table.dart';
import 'euc_kr_table.dart';
import 'gbk_table.dart';
import 'shift_jis_table.dart';

/// 按 [charset] 解码 [bytes]。解码不抛错：无法映射的字节以 U+FFFD 代替，
/// 与浏览器 TextDecoder 的容错行为一致，插件拿到文本继续解析。
String decodePluginText(Uint8List bytes, String? charset) {
  final name = (charset ?? '').trim().toLowerCase().replaceAll('_', '-');
  switch (name) {
    case 'gbk':
    case 'gb2312':
    case 'gb-2312':
    case 'gb18030':
    case 'gb-18030':
    case 'x-gbk':
    case 'chinese':
    case 'csiso58gb231280':
      return _decodeDoubleByte(bytes, _gbkTable(), trailIndex: _gbkTrailIndex);
    case 'big5':
    case 'big5-hkscs':
    case 'cn-big5':
    case 'x-x-big5':
      return _decodeDoubleByte(bytes, _big5Table(), trailIndex: _big5TrailIndex);
    case 'shift-jis':
    case 'shiftjis':
    case 'sjis':
    case 's-jis':
    case 'x-sjis':
    case 'ms932':
    case 'windows-31j':
    case 'cp932':
      return _decodeDoubleByte(
        bytes,
        _shiftJisTable(),
        columns: 188,
        leadIndex: _shiftJisLeadIndex,
        trailIndex: _shiftJisTrailIndex,
        // 半角片假名 0xA1–0xDF 单字节直通 U+FF61–U+FF9F。
        singleByteHigh: (b) => b >= 0xA1 && b <= 0xDF ? 0xFF61 + b - 0xA1 : null,
      );
    case 'euc-kr':
    case 'euckr':
    case 'korean':
    case 'ks-c-5601-1987':
    case 'ksc5601':
    case 'windows-949':
    case 'cp949':
    case 'uhc':
      return _decodeDoubleByte(bytes, _eucKrTable(), columns: 94, trailIndex: _eucKrTrailIndex);
    case 'latin1':
    case 'iso-8859-1':
    case 'iso8859-1':
    case 'iso88591':
      return String.fromCharCodes(bytes);
    case 'windows-1252':
    case 'cp1252':
      return String.fromCharCodes(bytes.map((b) => _cp1252High[b] ?? b));
    case 'utf-16le':
    case 'utf-16-le':
      return _decodeUtf16(bytes, littleEndian: true);
    case 'utf-16be':
    case 'utf-16-be':
      return _decodeUtf16(bytes, littleEndian: false);
    case 'utf-16':
      // 带 BOM 按 BOM 定序，无 BOM 按小端（TextDecoder 默认）。
      if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
        return _decodeUtf16(bytes, littleEndian: false);
      }
      return _decodeUtf16(bytes, littleEndian: true);
    default:
      // utf-8 及未知字符集统一 UTF-8 容错。
      return utf8.decode(bytes, allowMalformed: true);
  }
}

/// windows-1252 在 0x80–0x9F 与 Latin1 不同的映射（其余同 Latin1）。
const _cp1252High = <int, int>{
  0x80: 0x20AC,
  0x82: 0x201A,
  0x83: 0x0192,
  0x84: 0x201E,
  0x85: 0x2026,
  0x86: 0x2020,
  0x87: 0x2021,
  0x88: 0x02C6,
  0x89: 0x2030,
  0x8A: 0x0160,
  0x8B: 0x2039,
  0x8C: 0x0152,
  0x8E: 0x017D,
  0x91: 0x2018,
  0x92: 0x2019,
  0x93: 0x201C,
  0x94: 0x201D,
  0x95: 0x2022,
  0x96: 0x2013,
  0x97: 0x2014,
  0x98: 0x02DC,
  0x99: 0x2122,
  0x9A: 0x0161,
  0x9B: 0x203A,
  0x9C: 0x0153,
  0x9E: 0x017E,
  0x9F: 0x0178,
};

Uint16List? _gbkTableCache;
Uint16List? _big5TableCache;
Uint16List? _shiftJisTableCache;
Uint16List? _eucKrTableCache;

Uint16List _gbkTable() => _gbkTableCache ??= _parseTable(gbkTableBase64);
Uint16List _big5Table() => _big5TableCache ??= _parseTable(big5TableBase64);
Uint16List _shiftJisTable() => _shiftJisTableCache ??= _parseTable(shiftJisTableBase64);
Uint16List _eucKrTable() => _eucKrTableCache ??= _parseTable(eucKrTableBase64);

/// base64 的 uint16 小端表 → Uint16List（首次使用时解析，之后缓存）。
Uint16List _parseTable(String base64Text) {
  final raw = base64Decode(base64Text);
  final table = Uint16List(raw.length ~/ 2);
  for (var i = 0; i < table.length; i++) {
    table[i] = raw[i * 2] | (raw[i * 2 + 1] << 8);
  }
  return table;
}

/// GBK 尾字节 0x40–0xFE（除 0x7F）→ 表内列号，非法返回 -1。
int _gbkTrailIndex(int trail) {
  if (trail < 0x40 || trail > 0xFE || trail == 0x7F) return -1;
  return trail < 0x7F ? trail - 0x40 : trail - 0x41;
}

/// Big5 尾字节 0x40–0x7E / 0xA1–0xFE → 表内列号，非法返回 -1。
int _big5TrailIndex(int trail) {
  if (trail >= 0x40 && trail <= 0x7E) return trail - 0x40;
  if (trail >= 0xA1 && trail <= 0xFE) return 63 + trail - 0xA1;
  return -1;
}

/// Shift_JIS 首字节 0x81–0x9F / 0xE0–0xFC → 表内行号，非法返回 -1。
int _shiftJisLeadIndex(int lead) {
  if (lead >= 0x81 && lead <= 0x9F) return lead - 0x81;
  if (lead >= 0xE0 && lead <= 0xFC) return 31 + lead - 0xE0;
  return -1;
}

/// Shift_JIS 尾字节 0x40–0x7E / 0x80–0xFC → 表内列号，非法返回 -1。
int _shiftJisTrailIndex(int trail) {
  if (trail >= 0x40 && trail <= 0x7E) return trail - 0x40;
  if (trail >= 0x80 && trail <= 0xFC) return 63 + trail - 0x80;
  return -1;
}

/// EUC-KR 尾字节 0xA1–0xFE → 表内列号，非法返回 -1。
int _eucKrTrailIndex(int trail) => trail >= 0xA1 && trail <= 0xFE ? trail - 0xA1 : -1;

/// 双字节字符集解码：0x00–0x7F 单字节直通，首字节（默认 0x81–0xFE）
/// 查表；[singleByteHigh] 命中的高位单字节（如 Shift_JIS 半角片假名）
/// 直通其映射。其余单字节（0x80、0xFF 等，按 python codec 结果无映射）
/// 与未映射/截断的双字节序列以 U+FFFD 代替，未映射时只吞首字节、
/// 尾字节重处理。
String _decodeDoubleByte(
  Uint8List bytes,
  Uint16List table, {
  required int Function(int) trailIndex,
  int? columns,
  int Function(int) leadIndex = _defaultLeadIndex,
  int? Function(int)? singleByteHigh,
}) {
  final cols = columns ?? table.length ~/ 126;
  final out = StringBuffer();
  var i = 0;
  while (i < bytes.length) {
    final lead = bytes[i];
    if (lead < 0x80) {
      out.writeCharCode(lead);
      i++;
      continue;
    }
    final single = singleByteHigh?.call(lead);
    if (single != null) {
      out.writeCharCode(single);
      i++;
      continue;
    }
    final row = leadIndex(lead);
    if (row >= 0 && i + 1 < bytes.length) {
      final column = trailIndex(bytes[i + 1]);
      if (column >= 0) {
        final code = table[row * cols + column];
        if (code != 0) {
          out.writeCharCode(code);
          i += 2;
          continue;
        }
      }
    }
    out.writeCharCode(0xFFFD);
    i++;
  }
  return out.toString();
}

/// GBK/Big5/EUC-KR 首字节 0x81–0xFE → 表内行号，非法返回 -1。
int _defaultLeadIndex(int lead) => lead >= 0x81 && lead <= 0xFE ? lead - 0x81 : -1;

String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
  var start = 0;
  // 与声明序一致的 BOM 跳过。
  if (bytes.length >= 2) {
    if (littleEndian && bytes[0] == 0xFF && bytes[1] == 0xFE) start = 2;
    if (!littleEndian && bytes[0] == 0xFE && bytes[1] == 0xFF) start = 2;
  }
  final units = <int>[];
  for (var i = start; i + 1 < bytes.length; i += 2) {
    units.add(littleEndian ? bytes[i] | (bytes[i + 1] << 8) : (bytes[i] << 8) | bytes[i + 1]);
  }
  if ((bytes.length - start).isOdd) units.add(0xFFFD);
  // 未配对的代理项换成 U+FFFD，避免孤代理进入 JSON/界面。
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      final next = i + 1 < units.length ? units[i + 1] : 0;
      if (next < 0xDC00 || next > 0xDFFF) units[i] = 0xFFFD;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      final prev = i > 0 ? units[i - 1] : 0;
      if (prev < 0xD800 || prev > 0xDBFF) units[i] = 0xFFFD;
    }
  }
  return String.fromCharCodes(units);
}
