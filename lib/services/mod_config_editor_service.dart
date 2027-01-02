import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'android_storage_service.dart';
import 'local_mod_patcher_service.dart';

/// 单个配置项在可视化面板中的控件类型
enum ModConfigFieldType {
  boolean,
  singleChoice,
  multiChoice,
  integer,
  decimal,
  text,
  rawJson,
}

/// 单个可可视化调节的配置项定义
class ModConfigField {
  ModConfigField({
    required this.path,
    required this.keyName,
    required this.humanLabelEn,
    required this.section,
    required this.description,
    required this.type,
    required this.value,
    this.defaultValue,
    this.allowedValues = const [],
    this.allowBlank = false,
    this.allowMultiple = false,
    this.storeAsString = false,
    this.fromSchema = false,
  });

  /// JSON 节点路径（如 ['TractorRadius'] 或 ['Controls', 'ActivateKey']）
  final List<String> path;
  final String keyName;

  /// 将驼峰/下划线拆分为适合翻译的英文短语
  final String humanLabelEn;

  /// 所属分组名（来自 ConfigSchema.Section 或嵌套父键名，顶层未分组为空字符串）
  final String section;

  /// 来自 ConfigSchema 的说明文字
  final String description;
  final ModConfigFieldType type;

  /// 当前编辑中的值
  dynamic value;

  /// 若 ConfigSchema 声明了 Default，记录其默认值供「恢复默认」使用
  final dynamic defaultValue;

  /// 可选值列表（来自 ConfigSchema.AllowValues）
  final List<String> allowedValues;
  final bool allowBlank;
  final bool allowMultiple;

  /// 是否应以字符串形式写回 config.json（Content Patcher 规范要求 config.json 值保持字符串格式）
  final bool storeAsString;
  final bool fromSchema;

  String get pathKey => path.join('.');
}

/// 单个本地 MOD 的完整可编辑配置文档（融合 config.json 与 content.json 的 ConfigSchema）
class ModConfigDocument {
  ModConfigDocument({
    required this.folderName,
    required this.targetConfigRelPath,
    required this.configFileExists,
    required this.hasSchema,
    required this.hasBackup,
    required this.originalRootJson,
    required this.fields,
  });

  final String folderName;

  /// 最终写入的 config.json 相对路径（若尚未进游戏则自动落到 content.json 同目录）
  final String targetConfigRelPath;
  final bool configFileExists;
  final bool hasSchema;
  final bool hasBackup;
  final Map<String, dynamic> originalRootJson;
  final List<ModConfigField> fields;

  bool get hasDefaultResettable => fields.any((f) => f.defaultValue != null);
}

/// 本地 MOD 可视化配置（config.json + Content Patcher ConfigSchema）解析与安全写回引擎
class ModConfigEditorService {
  /// 将驼峰或下划线风格的配置键名转为易读、易翻译的英文短语
  /// 如 `EnableWateringCan` -> `Enable Watering Can`，`tractor_radius` -> `tractor radius`
  static String splitHumanKey(String rawKey) {
    final cleaned = rawKey
        .replaceAll(RegExp(r'[_\-]+'), ' ')
        .replaceAllMapped(
          RegExp(r'([a-z0-9])([A-Z])'),
          (m) => '${m.group(1)} ${m.group(2)}',
        )
        .replaceAllMapped(
          RegExp(r'([A-Z]+)([A-Z][a-z])'),
          (m) => '${m.group(1)} ${m.group(2)}',
        )
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.isEmpty ? rawKey : cleaned;
  }

  /// 从可能极大的 content.json 文本中精准截取顶层 `"ConfigSchema": { ... }` 片段，避免整文件解析卡顿
  static Map<String, dynamic>? extractConfigSchemaMap(String? rawContentJson) {
    if (rawContentJson == null || rawContentJson.trim().isEmpty) return null;
    final keyMatch = RegExp(
      r'"ConfigSchema"\s*:\s*\{',
      caseSensitive: false,
    ).firstMatch(rawContentJson);
    if (keyMatch == null) return null;

    final openIdx = rawContentJson.indexOf('{', keyMatch.start);
    if (openIdx < 0) return null;

    int depth = 0;
    bool inString = false;
    bool escaped = false;
    int endIdx = -1;

    for (int i = openIdx; i < rawContentJson.length; i++) {
      final c = rawContentJson[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
      } else {
        if (c == '"') {
          inString = true;
        } else if (c == '{') {
          depth++;
        } else if (c == '}') {
          depth--;
          if (depth == 0) {
            endIdx = i;
            break;
          }
        }
      }
    }
    if (endIdx <= openIdx) return null;
    final snippet = rawContentJson.substring(openIdx, endIdx + 1);
    return LocalModPatcherService.parseJsoncObject(snippet);
  }

  /// 解析并融合 config.json 与 content.json ConfigSchema，构造可视化编辑模型
  static ModConfigDocument parseConfigDocument({
    required String folderName,
    required String targetConfigRelPath,
    String? rawConfigText,
    String? rawContentJsonText,
    bool configFileExists = false,
    bool hasBackup = false,
  }) {
    final configRoot =
        LocalModPatcherService.parseJsoncObject(rawConfigText ?? '') ??
            <String, dynamic>{};
    final schemaMap = extractConfigSchemaMap(rawContentJsonText);
    final fields = <ModConfigField>[];
    final handledTopKeysLower = <String>{};

    // 1. 优先按 Content Patcher 的 ConfigSchema 顺序构建受控配置项（自带下拉选项、分组与默认值）
    if (schemaMap != null && schemaMap.isNotEmpty) {
      schemaMap.forEach((key, rawDef) {
        if (rawDef is! Map) return;
        handledTopKeysLower.add(key.toLowerCase());

        final def = Map<String, dynamic>.from(rawDef);
        final allowValuesRaw = (def['AllowValues'] ?? '').toString().trim();
        final allowValues = allowValuesRaw.isEmpty
            ? <String>[]
            : allowValuesRaw
                .split(',')
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty)
                .toList();
        final allowBlank = def['AllowBlank'] == true ||
            def['AllowBlank']?.toString().toLowerCase() == 'true';
        final allowMultiple = def['AllowMultiple'] == true ||
            def['AllowMultiple']?.toString().toLowerCase() == 'true';
        final desc = (def['Description'] ?? '').toString().trim();
        final section = (def['Section'] ?? '').toString().trim();

        // 在 config.json 中大小写不敏感查找已有值
        String actualKey = key;
        dynamic existingVal;
        bool foundInConfig = false;
        for (final entry in configRoot.entries) {
          if (entry.key.toLowerCase() == key.toLowerCase()) {
            actualKey = entry.key;
            existingVal = entry.value;
            foundInConfig = true;
            break;
          }
        }

        final rawDefault = def['Default'];
        final defaultStr = rawDefault?.toString() ??
            (allowValues.isNotEmpty ? allowValues.first : '');

        // 判断是否为纯布尔选项（AllowValues 仅含 true / false，或原值/默认值为 bool）
        final isBoolSchema = (allowValues.length == 2 &&
                allowValues.map((e) => e.toLowerCase()).toSet().containsAll(
                  const {'true', 'false'},
                )) ||
            (allowValues.isEmpty &&
                (existingVal is bool || rawDefault is bool));

        final storeAsString = foundInConfig ? (existingVal is String) : true;

        if (isBoolSchema && !allowMultiple) {
          final currentBool = foundInConfig
              ? _toBool(existingVal)
              : _toBool(rawDefault ?? defaultStr);
          fields.add(
            ModConfigField(
              path: [actualKey],
              keyName: actualKey,
              humanLabelEn: splitHumanKey(actualKey),
              section: section,
              description: desc,
              type: ModConfigFieldType.boolean,
              value: currentBool,
              defaultValue: _toBool(rawDefault ?? defaultStr),
              allowedValues: allowValues,
              allowBlank: allowBlank,
              allowMultiple: false,
              storeAsString: storeAsString,
              fromSchema: true,
            ),
          );
        } else if (allowValues.isNotEmpty && allowMultiple) {
          final curStr = foundInConfig
              ? (existingVal?.toString() ?? '')
              : defaultStr;
          final curSelected = curStr
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          final defSelected = defaultStr
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          fields.add(
            ModConfigField(
              path: [actualKey],
              keyName: actualKey,
              humanLabelEn: splitHumanKey(actualKey),
              section: section,
              description: desc,
              type: ModConfigFieldType.multiChoice,
              value: curSelected,
              defaultValue: defSelected,
              allowedValues: allowValues,
              allowBlank: allowBlank,
              allowMultiple: true,
              storeAsString: true,
              fromSchema: true,
            ),
          );
        } else if (allowValues.isNotEmpty) {
          final curStr = foundInConfig
              ? (existingVal?.toString().trim() ?? '')
              : defaultStr.trim();
          fields.add(
            ModConfigField(
              path: [actualKey],
              keyName: actualKey,
              humanLabelEn: splitHumanKey(actualKey),
              section: section,
              description: desc,
              type: ModConfigFieldType.singleChoice,
              value: curStr,
              defaultValue: defaultStr.trim(),
              allowedValues: allowValues,
              allowBlank: allowBlank,
              allowMultiple: false,
              storeAsString: true,
              fromSchema: true,
            ),
          );
        } else {
          // 自由值配置（根据现有值或默认值推导数字或文本）
          final effective = foundInConfig ? existingVal : rawDefault;
          final inferred = _inferPrimitiveField(
            path: [actualKey],
            keyName: actualKey,
            section: section,
            description: desc,
            value: effective ?? '',
            defaultValue: rawDefault,
            fromSchema: true,
            forceStringIfNew: !foundInConfig,
          );
          fields.add(inferred);
        }
      });
    }

    // 2. 展开 config.json 中其余字段（完整兼容纯 C# .dll 模组与含嵌套子对象的配置）
    void walkConfigMap(
      Map<String, dynamic> map,
      List<String> prefixPath,
      String section,
      int depth,
    ) {
      map.forEach((key, val) {
        if (depth == 0 && handledTopKeysLower.contains(key.toLowerCase())) {
          return;
        }
        final curPath = [...prefixPath, key];
        if (val is Map && depth < 2 && val.isNotEmpty) {
          final nestedMap = Map<String, dynamic>.from(val);
          final nextSection =
              section.isEmpty ? splitHumanKey(key) : '$section · ${splitHumanKey(key)}';
          walkConfigMap(nestedMap, curPath, nextSection, depth + 1);
        } else if (val is Map || val is List) {
          fields.add(
            ModConfigField(
              path: curPath,
              keyName: key,
              humanLabelEn: splitHumanKey(key),
              section: section,
              description: '',
              type: ModConfigFieldType.rawJson,
              value: const JsonEncoder.withIndent('  ').convert(val),
            ),
          );
        } else {
          fields.add(
            _inferPrimitiveField(
              path: curPath,
              keyName: key,
              section: section,
              description: '',
              value: val,
            ),
          );
        }
      });
    }

    walkConfigMap(configRoot, const [], '', 0);

    return ModConfigDocument(
      folderName: folderName,
      targetConfigRelPath: targetConfigRelPath,
      configFileExists: configFileExists,
      hasSchema: schemaMap != null && schemaMap.isNotEmpty,
      hasBackup: hasBackup,
      originalRootJson: _deepCloneMap(configRoot),
      fields: fields,
    );
  }

  static ModConfigField _inferPrimitiveField({
    required List<String> path,
    required String keyName,
    required String section,
    required String description,
    required dynamic value,
    dynamic defaultValue,
    bool fromSchema = false,
    bool forceStringIfNew = false,
  }) {
    if (value is bool) {
      return ModConfigField(
        path: path,
        keyName: keyName,
        humanLabelEn: splitHumanKey(keyName),
        section: section,
        description: description,
        type: ModConfigFieldType.boolean,
        value: value,
        defaultValue: defaultValue is bool ? defaultValue : null,
        storeAsString: false,
        fromSchema: fromSchema,
      );
    }
    if (value is int) {
      return ModConfigField(
        path: path,
        keyName: keyName,
        humanLabelEn: splitHumanKey(keyName),
        section: section,
        description: description,
        type: ModConfigFieldType.integer,
        value: value,
        defaultValue: defaultValue is int ? defaultValue : null,
        storeAsString: false,
        fromSchema: fromSchema,
      );
    }
    if (value is double) {
      return ModConfigField(
        path: path,
        keyName: keyName,
        humanLabelEn: splitHumanKey(keyName),
        section: section,
        description: description,
        type: ModConfigFieldType.decimal,
        value: value,
        defaultValue: defaultValue is num ? defaultValue.toDouble() : null,
        storeAsString: false,
        fromSchema: fromSchema,
      );
    }
    // 兼容字符串形式的布尔值（如 Content Patcher config.json 里的 "true"/"false"）
    final str = (value ?? '').toString();
    final lower = str.trim().toLowerCase();
    if (lower == 'true' || lower == 'false') {
      return ModConfigField(
        path: path,
        keyName: keyName,
        humanLabelEn: splitHumanKey(keyName),
        section: section,
        description: description,
        type: ModConfigFieldType.boolean,
        value: lower == 'true',
        defaultValue:
            defaultValue != null ? _toBool(defaultValue) : null,
        storeAsString: true,
        fromSchema: fromSchema,
      );
    }
    return ModConfigField(
      path: path,
      keyName: keyName,
      humanLabelEn: splitHumanKey(keyName),
      section: section,
      description: description,
      type: ModConfigFieldType.text,
      value: str,
      defaultValue: defaultValue?.toString(),
      storeAsString: forceStringIfNew || value is String,
      fromSchema: fromSchema,
    );
  }

  static bool _toBool(dynamic raw) {
    if (raw is bool) return raw;
    return raw?.toString().trim().toLowerCase() == 'true';
  }

  static Map<String, dynamic> _deepCloneMap(Map<String, dynamic> src) {
    return jsonDecode(jsonEncode(src)) as Map<String, dynamic>;
  }

  /// 将可视化面板的当前修改安全序列化回标准合法的 config.json 字符串（强制二次 jsonDecode 自检）
  static String serializeUpdatedConfig(ModConfigDocument doc) {
    final root = _deepCloneMap(doc.originalRootJson);

    for (final field in doc.fields) {
      dynamic encodedValue;
      switch (field.type) {
        case ModConfigFieldType.boolean:
          final b = field.value == true;
          encodedValue = field.storeAsString ? (b ? 'true' : 'false') : b;
          break;
        case ModConfigFieldType.singleChoice:
          encodedValue = (field.value ?? '').toString();
          break;
        case ModConfigFieldType.multiChoice:
          final list = (field.value is List)
              ? (field.value as List).map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
              : <String>[];
          encodedValue = list.join(', ');
          break;
        case ModConfigFieldType.integer:
          final parsed = field.value is int
              ? field.value as int
              : int.tryParse(field.value.toString().trim());
          if (parsed == null) {
            throw FormatException('配置项「${field.keyName}」必须是有效整数');
          }
          encodedValue = field.storeAsString ? parsed.toString() : parsed;
          break;
        case ModConfigFieldType.decimal:
          final parsed = field.value is num
              ? (field.value as num).toDouble()
              : double.tryParse(field.value.toString().trim());
          if (parsed == null) {
            throw FormatException('配置项「${field.keyName}」必须是有效数字');
          }
          encodedValue = field.storeAsString ? parsed.toString() : parsed;
          break;
        case ModConfigFieldType.text:
          encodedValue = (field.value ?? '').toString();
          break;
        case ModConfigFieldType.rawJson:
          try {
            encodedValue = jsonDecode((field.value ?? '').toString());
          } catch (_) {
            throw FormatException('高级 JSON 项「${field.keyName}」语法不合法，请检查引号或逗号');
          }
          break;
      }
      _setNestedValue(root, field.path, encodedValue);
    }

    final formatted = const JsonEncoder.withIndent('  ').convert(root);
    // 强制二次校验，确保写进 SMAPI Mods 目录的永远是 100% 合法 JSON
    final verify = jsonDecode(formatted);
    if (verify is! Map<String, dynamic>) {
      throw const FormatException('生成的 config.json 根节点结构异常');
    }
    return '$formatted\n';
  }

  static void _setNestedValue(
    Map<String, dynamic> root,
    List<String> path,
    dynamic value,
  ) {
    if (path.isEmpty) return;
    Map<String, dynamic> cur = root;
    for (int i = 0; i < path.length - 1; i++) {
      final seg = path[i];
      final existing = cur[seg];
      if (existing is Map<String, dynamic>) {
        cur = existing;
      } else if (existing is Map) {
        final converted = Map<String, dynamic>.from(existing);
        cur[seg] = converted;
        cur = converted;
      } else {
        final created = <String, dynamic>{};
        cur[seg] = created;
        cur = created;
      }
    }
    cur[path.last] = value;
  }

  /// 计算 config.json 的目标相对路径（若已有则沿用，若未生成则放在 content.json 同目录）
  static String resolveTargetConfigRelPath({
    required String configRelPath,
    required String contentJsonRelPath,
  }) {
    if (configRelPath.trim().isNotEmpty) return configRelPath.trim();
    if (contentJsonRelPath.trim().isNotEmpty) {
      final norm = contentJsonRelPath.trim().replaceAll('\\', '/');
      final lastSlash = norm.lastIndexOf('/');
      if (lastSlash > 0) {
        return '${norm.substring(0, lastSlash)}/config.json';
      }
    }
    return 'config.json';
  }

  /// 双端读取并解析指定本地 MOD 的配置文档
  static Future<ModConfigDocument> loadModConfig({
    required String modsDir,
    required String folderName,
    required String configRelPath,
    required String contentJsonRelPath,
    required bool hasConfigBackup,
    required bool useAndroidShizuku,
  }) async {
    final targetRel = resolveTargetConfigRelPath(
      configRelPath: configRelPath,
      contentJsonRelPath: contentJsonRelPath,
    );

    String rawConfig = '';
    if (configRelPath.trim().isNotEmpty) {
      rawConfig = await _readText(
        modsDir: modsDir,
        folderName: folderName,
        relPath: configRelPath.trim(),
        useAndroidShizuku: useAndroidShizuku,
      );
    }

    String rawContent = '';
    if (contentJsonRelPath.trim().isNotEmpty) {
      rawContent = await _readText(
        modsDir: modsDir,
        folderName: folderName,
        relPath: contentJsonRelPath.trim(),
        useAndroidShizuku: useAndroidShizuku,
      );
    }

    return parseConfigDocument(
      folderName: folderName,
      targetConfigRelPath: targetRel,
      rawConfigText: rawConfig,
      rawContentJsonText: rawContent,
      configFileExists: rawConfig.trim().isNotEmpty,
      hasBackup: hasConfigBackup,
    );
  }

  /// 双端安全保存可视化修改后的 config.json（首次修改自动备份原版 config.json.stardewnw_orig）
  static Future<bool> saveModConfig({
    required String modsDir,
    required ModConfigDocument doc,
    required bool useAndroidShizuku,
  }) async {
    final serialized = serializeUpdatedConfig(doc);
    if (useAndroidShizuku) {
      return AndroidStorageService.shizukuWriteModTextFile(
        modsDir: modsDir,
        folderName: doc.folderName,
        relPath: doc.targetConfigRelPath,
        content: serialized,
        backupIfAbsent: true,
      );
    }

    final file = File(p.join(modsDir, doc.folderName, doc.targetConfigRelPath));
    await file.parent.create(recursive: true);
    if (await file.exists()) {
      final backup = File('${file.path}.stardewnw_orig');
      if (!await backup.exists()) {
        await file.copy(backup.path);
      }
    }
    await file.writeAsString(serialized);
    return true;
  }

  /// 一键还原首次修改前自动备份的原版 config.json
  static Future<bool> restoreBackupConfig({
    required String modsDir,
    required ModConfigDocument doc,
    required bool useAndroidShizuku,
  }) async {
    if (useAndroidShizuku) {
      return AndroidStorageService.shizukuRestoreOrDeleteModFile(
        modsDir: modsDir,
        folderName: doc.folderName,
        relPath: doc.targetConfigRelPath,
        restoreFromBackup: true,
      );
    }
    final target =
        File(p.join(modsDir, doc.folderName, doc.targetConfigRelPath));
    final backup = File('${target.path}.stardewnw_orig');
    if (!await backup.exists()) return false;
    await backup.copy(target.path);
    await backup.delete();
    return true;
  }

  static Future<String> _readText({
    required String modsDir,
    required String folderName,
    required String relPath,
    required bool useAndroidShizuku,
  }) async {
    if (useAndroidShizuku) {
      return AndroidStorageService.shizukuReadModTextFile(
        modsDir: modsDir,
        folderName: folderName,
        relPath: relPath,
      );
    }
    final file = File(p.join(modsDir, folderName, relPath));
    if (!await file.exists()) return '';
    try {
      return await file.readAsString();
    } catch (_) {
      return '';
    }
  }
}
