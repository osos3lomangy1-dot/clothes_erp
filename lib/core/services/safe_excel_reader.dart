import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:excel/excel.dart';
import 'package:xml/xml.dart';

/// User-facing exception thrown by [SafeExcelReader] with a clean Arabic message.
class ExcelUserException implements Exception {
  final String message;

  const ExcelUserException(this.message);

  @override
  String toString() => message;
}

/// Parsed workbook representation independent of `excel` package internals.
class SafeExcelWorkbook {
  final Map<String, List<List<String>>> sheets;

  const SafeExcelWorkbook(this.sheets);
}

/// Resilient `.xlsx` reader that:
/// 1. Sanitizes `xl/styles.xml` in memory to strip/fix invalid custom
///    `numFmtId < 164` entries before calling `Excel.decodeBytes`.
/// 2. Falls back to direct ZIP + XML parsing (`xl/workbook.xml`,
///    `xl/_rels/workbook.xml.rels`, `xl/sharedStrings.xml`,
///    `xl/worksheets/sheet*.xml`) if `Excel.decodeBytes` throws any error
///    (e.g. `Null check operator used on a null value` from WPS/Google Sheets).
class SafeExcelReader {
  const SafeExcelReader._();

  static const String unsupportedOrEncryptedMessage =
      'الملف محمي بكلمة سر أو بصيغة قديمة غير مدعومة؛ يرجى فتحه في Excel وحفظه بصيغة Excel Workbook (.xlsx) بدون كلمة سر.';

  static bool _isOle2Header(Uint8List bytes) {
    if (bytes.length < 8) return false;
    const magic = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for (var i = 0; i < 8; i++) {
      if (bytes[i] != magic[i]) return false;
    }
    return true;
  }

  static bool _isEncryptedArchive(Archive archive) {
    for (final f in archive.files) {
      final p = _normZipPath(f.name);
      if (p == 'encryptioninfo' || p == 'encryptedpackage') {
        return true;
      }
    }
    return false;
  }

  static SafeExcelWorkbook read(Uint8List bytes) {
    if (bytes.isEmpty) {
      throw const ExcelUserException(
        'الملف المختار فارغ؛ يرجى اختيار ملف Excel صالح بصيغة (.xlsx).',
      );
    }

    if (_isOle2Header(bytes)) {
      throw const ExcelUserException(unsupportedOrEncryptedMessage);
    }

    Archive? archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      archive = null;
    }

    if (archive == null || _isEncryptedArchive(archive)) {
      throw const ExcelUserException(unsupportedOrEncryptedMessage);
    }

    // Step 1: Try `Excel.decodeBytes` on sanitized bytes first
    final sanitizedBytes = _sanitizeStylesInArchive(archive, bytes);
    try {
      final excel = Excel.decodeBytes(sanitizedBytes);
      final sheets = <String, List<List<String>>>{};
      Map<String, List<List<String>>>? xmlSheetsCache;

      for (final entry in excel.tables.entries) {
        final sheetName = entry.key;
        final rawRows = entry.value.rows;
        final hasFormula = rawRows.any(
          (row) => row.any((cell) => cell?.value is FormulaCellValue),
        );
        if (hasFormula && xmlSheetsCache == null) {
          try {
            xmlSheetsCache = _parseArchiveXmlDirectly(archive).sheets;
          } catch (_) {
            xmlSheetsCache = const {};
          }
        }
        final xmlRows = xmlSheetsCache?[sheetName];

        final parsedRows = <List<String>>[];
        for (var r = 0; r < rawRows.length; r++) {
          final row = rawRows[r];
          final parsedRow = <String>[];
          for (var c = 0; c < row.length; c++) {
            final cell = row[c];
            if (cell?.value is FormulaCellValue) {
              final xmlVal =
                  (xmlRows != null &&
                      r < xmlRows.length &&
                      c < xmlRows[r].length)
                  ? xmlRows[r][c]
                  : '';
              parsedRow.add(cleanCellText(xmlVal));
            } else {
              parsedRow.add(_cellText(cell));
            }
          }
          parsedRows.add(List<String>.unmodifiable(parsedRow));
        }
        sheets[sheetName] = List<List<String>>.unmodifiable(parsedRows);
      }
      if (sheets.isNotEmpty) {
        return SafeExcelWorkbook(sheets);
      }
    } catch (_) {
      // Fall through to direct XML/ZIP parser.
    }

    // Step 2: Direct XML/ZIP fallback (zero dependency on styles/themes)
    try {
      return _parseArchiveXmlDirectly(archive);
    } catch (_) {
      throw const ExcelUserException(unsupportedOrEncryptedMessage);
    }
  }

  static Uint8List _sanitizeStylesInArchive(
    Archive archive,
    Uint8List rawBytes,
  ) {
    final stylesIndex = archive.files.indexWhere(
      (f) => f.name.toLowerCase() == 'xl/styles.xml',
    );
    if (stylesIndex < 0) return rawBytes;

    try {
      final stylesFile = archive.files[stylesIndex];
      final xmlText = utf8.decode(
        stylesFile.content as List<int>,
        allowMalformed: true,
      );
      final doc = XmlDocument.parse(xmlText);
      bool modified = false;

      for (final numFmts in doc.findAllElements('numFmts')) {
        final toRemove = <XmlElement>[];
        for (final nf in numFmts.findElements('numFmt')) {
          final idStr = nf.getAttribute('numFmtId');
          final id = int.tryParse(idStr ?? '');
          if (id != null && id < 164) {
            toRemove.add(nf);
          }
        }
        if (toRemove.isNotEmpty) {
          for (final el in toRemove) {
            el.parent?.children.remove(el);
          }
          final remaining = numFmts.findElements('numFmt').length;
          numFmts.setAttribute('count', '$remaining');
          modified = true;
        }
      }

      if (!modified) return rawBytes;

      final updatedBytes = utf8.encode(doc.toXmlString());
      final rebuilt = Archive();
      for (var i = 0; i < archive.files.length; i++) {
        final f = archive.files[i];
        if (!f.isFile) continue;
        if (i == stylesIndex) {
          rebuilt.addFile(
            ArchiveFile(f.name, updatedBytes.length, updatedBytes),
          );
        } else {
          final content = f.content as List<int>;
          rebuilt.addFile(ArchiveFile(f.name, content.length, content));
        }
      }
      final encoded = ZipEncoder().encode(rebuilt);
      return encoded != null ? Uint8List.fromList(encoded) : rawBytes;
    } catch (_) {
      return rawBytes;
    }
  }

  static SafeExcelWorkbook _parseArchiveXmlDirectly(Archive archive) {
    final filesByPath = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (!f.isFile) continue;
      filesByPath[_normZipPath(f.name)] = f;
    }

    // 1. Shared strings
    final sharedStrings = <String>[];
    final ssFile = filesByPath['xl/sharedstrings.xml'];
    if (ssFile != null) {
      final ssDoc = XmlDocument.parse(
        utf8.decode(ssFile.content as List<int>, allowMalformed: true),
      );
      for (final si in ssDoc.findAllElements('si')) {
        final buf = StringBuffer();
        for (final t in si.findAllElements('t')) {
          buf.write(t.innerText);
        }
        sharedStrings.add(buf.toString());
      }
    }

    // 2. Workbook relationships (rId -> target path)
    final relsMap = <String, String>{};
    final relsFile = filesByPath['xl/_rels/workbook.xml.rels'];
    if (relsFile != null) {
      final relsDoc = XmlDocument.parse(
        utf8.decode(relsFile.content as List<int>, allowMalformed: true),
      );
      for (final rel in relsDoc.findAllElements('Relationship')) {
        final id = rel.getAttribute('Id');
        final target = rel.getAttribute('Target');
        if (id != null && target != null) {
          var clean = target.replaceAll('\\', '/');
          if (clean.startsWith('/')) {
            clean = clean.substring(1);
          }
          if (!clean.startsWith('xl/')) {
            clean = 'xl/$clean';
          }
          relsMap[id] = clean.toLowerCase();
        }
      }
    }

    // 3. Workbook sheets
    final sheets = <String, List<List<String>>>{};
    final wbFile = filesByPath['xl/workbook.xml'];
    if (wbFile != null) {
      final wbDoc = XmlDocument.parse(
        utf8.decode(wbFile.content as List<int>, allowMalformed: true),
      );
      var idx = 0;
      for (final sheetEl in wbDoc.findAllElements('sheet')) {
        idx++;
        final name = sheetEl.getAttribute('name') ?? 'Sheet$idx';
        final rId =
            sheetEl.getAttribute('r:id') ?? sheetEl.getAttribute('id') ?? '';
        final targetPath = relsMap[rId] ?? 'xl/worksheets/sheet$idx.xml';
        final sheetFile = filesByPath[targetPath];
        if (sheetFile != null) {
          sheets[name] = _parseWorksheetXml(
            utf8.decode(sheetFile.content as List<int>, allowMalformed: true),
            sharedStrings,
          );
        }
      }
    }

    // Fallback if workbook.xml didn't resolve sheets
    if (sheets.isEmpty) {
      final sheetPaths =
          filesByPath.keys
              .where(
                (p) =>
                    p.startsWith('xl/worksheets/sheet') && p.endsWith('.xml'),
              )
              .toList()
            ..sort();
      for (var i = 0; i < sheetPaths.length; i++) {
        final f = filesByPath[sheetPaths[i]]!;
        sheets['Sheet${i + 1}'] = _parseWorksheetXml(
          utf8.decode(f.content as List<int>, allowMalformed: true),
          sharedStrings,
        );
      }
    }

    return SafeExcelWorkbook(sheets);
  }

  static List<List<String>> _parseWorksheetXml(
    String xmlText,
    List<String> sharedStrings,
  ) {
    final doc = XmlDocument.parse(xmlText);
    final rowsMap = <int, Map<int, String>>{};
    var maxRow = -1;
    var fallbackRow = 0;

    for (final rowEl in doc.findAllElements('row')) {
      final rAttr = int.tryParse(rowEl.getAttribute('r') ?? '');
      final rowIdx = rAttr != null ? (rAttr - 1) : fallbackRow;
      fallbackRow = rowIdx + 1;
      if (rowIdx < 0) continue;
      if (rowIdx > maxRow) maxRow = rowIdx;

      final rowCells = rowsMap.putIfAbsent(rowIdx, () => <int, String>{});
      var fallbackCol = 0;

      for (final cEl in rowEl.findElements('c')) {
        final ref = cEl.getAttribute('r');
        final colIdx = ref != null ? _colIndexFromRef(ref) : fallbackCol;
        fallbackCol = colIdx + 1;
        if (colIdx < 0) continue;

        final type = cEl.getAttribute('t') ?? '';
        String value = '';
        if (type == 'inlineStr') {
          final buf = StringBuffer();
          for (final t in cEl.findAllElements('t')) {
            buf.write(t.innerText);
          }
          value = buf.toString();
        } else {
          final vEl = cEl.findElements('v').firstOrNull;
          final rawV = vEl?.innerText ?? '';
          if (type == 's') {
            final idx = int.tryParse(rawV.trim());
            if (idx != null && idx >= 0 && idx < sharedStrings.length) {
              value = sharedStrings[idx];
            }
          } else if (type == 'b') {
            value = (rawV.trim() == '1' || rawV.trim().toUpperCase() == 'TRUE')
                ? 'true'
                : 'false';
          } else {
            value = rawV;
          }
        }
        rowCells[colIdx] = cleanCellText(value);
      }
    }

    if (maxRow < 0) return const [];

    final result = <List<String>>[];
    for (var r = 0; r <= maxRow; r++) {
      final cells = rowsMap[r];
      if (cells == null || cells.isEmpty) {
        result.add(const []);
        continue;
      }
      var maxCol = 0;
      for (final c in cells.keys) {
        if (c > maxCol) maxCol = c;
      }
      result.add(
        List<String>.generate(
          maxCol + 1,
          (c) => cells[c] ?? '',
          growable: false,
        ),
      );
    }
    return result;
  }

  static int _colIndexFromRef(String ref) {
    var col = 0;
    var hasLetter = false;
    for (var i = 0; i < ref.length; i++) {
      final code = ref.codeUnitAt(i);
      if (code >= 65 && code <= 90) {
        hasLetter = true;
        col = col * 26 + (code - 64);
      } else if (code >= 97 && code <= 122) {
        hasLetter = true;
        col = col * 26 + (code - 96);
      } else {
        break;
      }
    }
    return hasLetter ? col - 1 : -1;
  }

  static String _normZipPath(String p) {
    var s = p.replaceAll('\\', '/').toLowerCase();
    if (s.startsWith('/')) s = s.substring(1);
    return s;
  }

  /// Strips invisible directional/BOM characters, normalizes NBSP/newlines, and trims.
  static String cleanCellText(String raw) {
    if (raw.isEmpty) return '';
    return raw
        .replaceAll('\u200F', '')
        .replaceAll('\u200E', '')
        .replaceAll('\uFEFF', '')
        .replaceAll('\u00A0', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
  }

  static String _cellText(Data? data) {
    final val = data?.value;
    if (val == null) return '';
    final raw = switch (val) {
      TextCellValue() => val.value.toString(),
      IntCellValue() => val.value.toString(),
      DoubleCellValue() => val.value.toString(),
      BoolCellValue() => val.value.toString(),
      DateCellValue() =>
        '${val.year.toString().padLeft(4, '0')}-${val.month.toString().padLeft(2, '0')}-${val.day.toString().padLeft(2, '0')}',
      DateTimeCellValue() =>
        '${val.year.toString().padLeft(4, '0')}-${val.month.toString().padLeft(2, '0')}-${val.day.toString().padLeft(2, '0')}',
      FormulaCellValue() => '',
      _ => val.toString(),
    };
    return cleanCellText(raw);
  }
}
