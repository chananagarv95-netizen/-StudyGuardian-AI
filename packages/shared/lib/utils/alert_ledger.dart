import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Alert ids this phone already raised (child) or showed (parent), kept in a
/// small file so background runs, which start fresh each time, remember them.
/// Only the newest [keep] ids are kept.
class AlertLedger {
  AlertLedger(this._file, {this.keep = 200});

  final File _file;
  final int keep;

  /// The ledger [name] in the app's private support directory.
  static Future<AlertLedger> open(String name) async =>
      AlertLedger(File('${(await getApplicationSupportDirectory()).path}/$name'));

  /// False until the first [add]: a new install has no history yet.
  bool get exists => _file.existsSync();

  List<String> _ids() => exists
      ? _file.readAsLinesSync().where((l) => l.isNotEmpty).toList()
      : <String>[];

  bool contains(String id) => _ids().contains(id);

  /// Records [ids] (creating the ledger even when [ids] is empty).
  void add(Iterable<String> ids) {
    final all = _ids();
    for (final id in ids) {
      if (!all.contains(id)) all.add(id);
    }
    final kept = all.length > keep ? all.sublist(all.length - keep) : all;
    final tmp = File('${_file.path}.tmp')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(kept.isEmpty ? '' : '${kept.join('\n')}\n');
    tmp.renameSync(_file.path); // atomic: a crash never leaves half a file
  }
}
