import 'package:heart_core/heart_core.dart';
import 'package:heart_sqlite/heart_sqlite.dart';
import 'package:path_provider/path_provider.dart';

Future<CellStore> openStore() async {
  final dir = await getApplicationSupportDirectory();
  return SqliteCellStore('${dir.path}/heart.db');
}
