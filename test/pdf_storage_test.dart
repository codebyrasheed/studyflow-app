import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:study_flow/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy path metadata and reader preferences survive loading and saving',
      () async {
    const path = '/storage/emulated/0/Download/lecture.pdf';
    SharedPreferences.setMockInitialValues({
      'pdfIndex': jsonEncode([
        {'p': path, 's': 4096, 'm': 1700000000000},
      ]),
      'pdfMeta': jsonEncode({
        path: {'f': 1, 'l': 12, 'c': 40},
      }),
      'pdfSort': 'nameAz',
      'pdfBg': 'sepia',
      'pdfBright': 0.75,
      'pdfKeepOn': true,
      'pdfHoriz': true,
      'pdfPaged': true,
    });

    final store = app.Store();
    await store.load();

    expect(store.pdfs, hasLength(1));
    expect(store.pdfs.single.path, path);
    expect(store.pdfs.single.fav, isTrue);
    expect(store.pdfs.single.lastPage, 12);
    expect(store.pdfs.single.pageCount, 40);
    expect(store.pdfSort, 'nameAz');
    expect(store.pdfBg, 'sepia');
    expect(store.pdfBright, 0.75);
    expect(store.pdfKeepOn, isTrue);
    expect(store.pdfHoriz, isTrue);
    expect(store.pdfPaged, isTrue);

    store.savePdfMeta();
    store.savePdfIndex();
    await Future<void>.delayed(Duration.zero);
    final preferences = await SharedPreferences.getInstance();
    final savedIndex = jsonDecode(preferences.getString('pdfIndex')!) as List;
    final savedMeta = jsonDecode(preferences.getString('pdfMeta')!) as Map;
    expect((savedIndex.single as Map)['p'], path);
    expect((savedMeta[path] as Map)['f'], 1);
    expect((savedMeta[path] as Map)['l'], 12);
    expect((savedMeta[path] as Map)['c'], 40);
  });

  test('URI metadata survives restart and remains saved when a file disappears',
      () async {
    const uri =
        'content://com.android.externalstorage.documents/document/primary%3ADownload%2Fbook.pdf';
    const canonicalPath = '/storage/emulated/0/Download/book.pdf';
    SharedPreferences.setMockInitialValues({});

    final store = app.Store();
    await store.load();
    final document = app.LibDoc(
      uri,
      8192,
      1700000000000,
      uri: uri,
      displayName: 'book.pdf',
      canonicalPath: canonicalPath,
    )
      ..fav = true
      ..lastPage = 8
      ..pageCount = 24;
    store.setPdfIndex([document]);
    await Future<void>.delayed(Duration.zero);

    final restartedStore = app.Store();
    await restartedStore.load();
    final reopened = restartedStore.pdfs.single;
    expect(reopened.path, uri);
    expect(reopened.uri, uri);
    expect(reopened.id, uri);
    expect(reopened.canonicalPath, canonicalPath);
    expect(reopened.fav, isTrue);
    expect(reopened.lastPage, 8);
    expect(reopened.pageCount, 24);

    restartedStore.removePdf(reopened.id);
    await Future<void>.delayed(Duration.zero);
    final preferences = await SharedPreferences.getInstance();
    expect(jsonDecode(preferences.getString('pdfIndex')!), isEmpty);
    final savedMeta = jsonDecode(preferences.getString('pdfMeta')!) as Map;
    expect((savedMeta[uri] as Map)['f'], 1);
    expect((savedMeta[uri] as Map)['l'], 8);
    expect((savedMeta[uri] as Map)['c'], 24);
  });

  test('incoming content and file URIs resolve to the existing PDF model', () {
    const contentUri = 'content://provider.documents/document/lecture.pdf';
    final content = app.LibDoc.fromIncomingMessage({
      'uri': contentUri,
      'name': 'lecture.pdf',
      'size': 4096,
      'modified': 1700000000000,
    });
    expect(content.uri, contentUri);
    expect(content.path, contentUri);
    expect(content.name, 'lecture.pdf');

    final file = app.LibDoc.fromIncomingMessage({
      'uri': 'file:///storage/emulated/0/Download/notes.pdf',
      'path': '/storage/emulated/0/Download/notes.pdf',
      'name': 'notes.pdf',
      'size': 1024,
    });
    expect(file.uri, isNull);
    expect(file.path, '/storage/emulated/0/Download/notes.pdf');
    expect(file.canonicalPath, file.path);
    expect(
      () => app.LibDoc.fromIncomingMessage({}),
      throwsFormatException,
    );
    expect(
      () =>
          app.LibDoc.fromIncomingMessage({'uri': 'https://example.test/a.pdf'}),
      throwsFormatException,
    );
  });

  test('incoming content URI reuses matching path progress and favourite',
      () async {
    const path = '/storage/emulated/0/Download/lecture.pdf';
    const uri =
        'content://com.android.externalstorage.documents/document/primary%3ADownload%2Flecture.pdf';
    SharedPreferences.setMockInitialValues({
      'pdfIndex': jsonEncode([
        {'p': path, 's': 4096, 'm': 1700000000000},
      ]),
      'pdfMeta': jsonEncode({
        path: {'f': 1, 'l': 17, 'c': 42, 's': 4096, 'm': 1700000000000},
      }),
    });

    final store = app.Store();
    await store.load();
    final opened = store.registerIncomingPdf(app.LibDoc.fromIncomingMessage({
      'uri': uri,
      'canonicalPath': path,
      'name': 'lecture.pdf',
      'size': 4096,
      'modified': 1700000000000,
    }));

    expect(store.pdfs, hasLength(1));
    expect(opened.uri, uri);
    expect(opened.fav, isTrue);
    expect(opened.lastPage, 17);
    expect(opened.pageCount, 42);
    expect(opened.metadataKey, path);
    await Future<void>.delayed(Duration.zero);
    final preferences = await SharedPreferences.getInstance();
    final savedIndex = jsonDecode(preferences.getString('pdfIndex')!) as List;
    final savedMeta = jsonDecode(preferences.getString('pdfMeta')!) as Map;
    expect((savedIndex.single as Map)['u'], uri);
    expect((savedMeta[path] as Map)['l'], 17);
  });

  test('repeated shared URI stays a single PDF and keeps reader metadata',
      () async {
    const uri = 'content://provider.documents/document/biology.pdf';
    SharedPreferences.setMockInitialValues({});
    final store = app.Store();
    await store.load();

    final first = app.LibDoc.fromIncomingMessage({
      'uri': uri,
      'name': 'biology.pdf',
      'size': 2048,
    })
      ..fav = true
      ..lastPage = 6
      ..pageCount = 19;
    store.registerIncomingPdf(first);
    final repeated = store.registerIncomingPdf(app.LibDoc.fromIncomingMessage({
      'uri': uri,
      'name': 'biology.pdf',
      'size': 2048,
    }));

    expect(store.pdfs, hasLength(1));
    expect(repeated.fav, isTrue);
    expect(repeated.lastPage, 6);
    expect(repeated.pageCount, 19);
  });
}
