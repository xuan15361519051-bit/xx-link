import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart'
    show GetFileVersionInfo, GetFileVersionInfoSize, VerQueryValue;

/// A self-hosted feed can accidentally point at an official setup with a valid
/// digest. Check the embedded identity before closing sessions or launching it.
bool isCommunityWindowsPackage(String path) {
  if (!Platform.isWindows || !path.toLowerCase().endsWith('.exe')) return false;
  return using((arena) {
    final file = path.toNativeUtf16(allocator: arena);
    final size = GetFileVersionInfoSize(file, nullptr);
    if (size <= 0 || size > 1024 * 1024) return false;
    final data = arena<Uint8>(size);
    if (GetFileVersionInfo(file, 0, size, data) == 0) return false;

    final value = arena<Pointer<Void>>();
    final length = arena<Uint32>();
    bool query(String key) =>
        VerQueryValue(
                data, key.toNativeUtf16(allocator: arena), value, length) !=
            0 &&
        value.value != nullptr;
    if (!query(r'\VarFileInfo\Translation') || length.value < 4) return false;
    final translation = value.value.cast<Uint16>();
    final table = [translation[0], translation[1]]
        .map((word) => word.toRadixString(16).padLeft(4, '0'))
        .join();
    bool matches(String key, String expected) =>
        query('\\StringFileInfo\\$table\\$key') &&
        length.value == expected.length + 1 &&
        value.value.cast<Utf16>().toDartString(length: expected.length) ==
            expected;
    return matches('OriginalFilename', 'XXLinkCommunity.exe') &&
        matches('ProductName', 'XX Link Community');
  });
}
