import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Android Storage Access Framework operations owned by Excel Reader.
class ExcelFolderService {
  static const MethodChannel _channel =
      MethodChannel('studyflow/excel_reader_storage');
  static const EventChannel _incomingChannel =
      EventChannel('studyflow/incoming_excel');

  const ExcelFolderService();

  bool get isAndroid => Platform.isAndroid;

  Stream<dynamic> get incomingExcelEvents =>
      _incomingChannel.receiveBroadcastStream();

  Future<List<Object?>> consumePendingIncomingExcel() async =>
      await _channel.invokeListMethod<Object?>('consumePendingIncomingExcel') ??
      const <Object?>[];

  Future<Map<String, dynamic>?> pickFolder() async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'pickExcelFolder',
    );
    if (result == null) return null;
    return Map<String, dynamic>.from(result);
  }

  Future<Map<String, dynamic>?> pickXlsxFile() async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'pickExcelFile',
    );
    return result == null ? null : Map<String, dynamic>.from(result);
  }

  Future<Map<String, dynamic>> readDocument(String uri) async {
    final result = await _channel.invokeMapMethod<String, Object?>(
      'readExcelDocument',
      {'uri': uri},
    );
    if (result == null)
      throw StateError('The document provider returned no file.');
    return Map<String, dynamic>.from(result);
  }

  Future<String> renameDocument(String uri, String name) async =>
      await _channel.invokeMethod<String>('renameExcelDocument', {
        'uri': uri,
        'name': name,
      }) ??
      '';

  Future<bool> deleteDocument(String uri) async =>
      await _channel.invokeMethod<bool>('deleteExcelDocument', {'uri': uri}) ??
      false;

  Future<bool> shareDocument(String uri, String name) async =>
      await _channel.invokeMethod<bool>('shareExcelDocument', {
        'uri': uri,
        'name': name,
      }) ??
      false;

  Future<List<Map<String, dynamic>>> scanSharedXlsx() async =>
      _rows('scanExcelMediaStore');

  Future<List<Map<String, dynamic>>> scanSelectedXlsx(
          List<String> uris) async =>
      _rows('scanExcelSelectedFolders', {'uris': uris});

  Future<List<Map<String, dynamic>>> _rows(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    final rows = await _channel.invokeListMethod<Object?>(method, arguments);
    return [
      for (final row in rows ?? const <Object?>[])
        if (row is Map) Map<String, dynamic>.from(row),
    ];
  }

  Future<bool> hasAccess(String uri) async =>
      await _channel.invokeMethod<bool>('hasExcelFolderAccess', {'uri': uri}) ??
      false;

  Future<void> releaseAccess(String uri) async {
    await _channel.invokeMethod<bool>('releaseExcelFolderAccess', {
      'uri': uri,
    });
  }
}
