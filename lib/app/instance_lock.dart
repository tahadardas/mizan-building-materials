import 'dart:io';

/// A handle nobody points at is closed by the collector, and the lock goes with
/// it: the ones taken are kept for as long as the program runs.
final _held = <RandomAccessFile>[];

/// Holds [file] for this copy of the program; null when another copy has it.
/// [wait] covers a restart, where the old process is still closing.
Future<RandomAccessFile?> lockInstance(
  File file, {
  Duration wait = const Duration(seconds: 4),
}) async {
  final handle = await file.open(mode: FileMode.write);
  final until = DateTime.now().add(wait);
  while (true) {
    try {
      await handle.lock(FileLock.exclusive);
      _held.add(handle);
      return handle;
    } catch (_) {
      if (!DateTime.now().isBefore(until)) {
        await handle.close();
        return null;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
}
