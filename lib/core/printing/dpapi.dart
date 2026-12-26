// Windows seals bytes to the signed-in account (DPAPI): the private signing key
// is never stored in the clear.
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

final class _Blob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}

typedef _CryptC =
    Int32 Function(
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<Void>,
      Uint32,
      Pointer<_Blob>,
    );
typedef _Crypt =
    int Function(
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<_Blob>,
      Pointer<Void>,
      Pointer<Void>,
      int,
      Pointer<_Blob>,
    );

const _noUi = 0x1;

Uint8List _run(String function, Uint8List input) {
  final call = DynamicLibrary.open(
    'crypt32.dll',
  ).lookupFunction<_CryptC, _Crypt>(function);
  final free = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>)
      >('LocalFree');
  return using((arena) {
    final data = arena<Uint8>(input.length)
      ..asTypedList(input.length).setAll(0, input);
    final from = arena<_Blob>()
      ..ref.size = input.length
      ..ref.data = data;
    final to = arena<_Blob>();
    final ok = call(from, nullptr, nullptr, nullptr, nullptr, _noUi, to);
    if (ok == 0) throw StateError('$function failed');
    final out = Uint8List.fromList(to.ref.data.asTypedList(to.ref.size));
    free(to.ref.data.cast());
    return out;
  });
}

Uint8List seal(Uint8List secret) => _run('CryptProtectData', secret);
Uint8List unseal(Uint8List sealed) => _run('CryptUnprotectData', sealed);
