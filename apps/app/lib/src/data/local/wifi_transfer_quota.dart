import 'dart:io';
import 'dart:math' as math;

import 'package:yomu/src/data/local/local_import_cleanup.dart';

/// 单文件或单次会话上传体积超限时抛出的内部异常（映射为 HTTP 413）。
final class WifiPayloadTooLargeException implements Exception {
  const WifiPayloadTooLargeException(this.limitBytes);

  final int limitBytes;
}

/// 单次上传流持有的会话额度租约：支持已知 `Content-Length` 原子预占与分块流实时增量扣减。
final class WifiQuotaLease {
  WifiQuotaLease._(
    this._quota, {
    required this.perFileLimit,
    required int initialReserved,
    required int generation,
  }) : _held = initialReserved,
       _generation = generation;

  final WifiSessionQuota _quota;
  final int perFileLimit;
  final int _generation;
  int _held;
  int _written = 0;
  bool _settled = false;

  int get writtenBytes => _written;

  /// 为新到达的 [bytes] 申请单文件与整次会话额度；任一超限或所属会话已重启/重置即返回 `false`。
  bool consume(int bytes) {
    if (_settled || bytes < 0 || !_quota._isCurrentGeneration(_generation)) {
      return false;
    }
    final nextWritten = _written + bytes;
    if (nextWritten > perFileLimit) return false;
    if (nextWritten > _held) {
      final delta = nextWritten - _held;
      if (!_quota._tryReserve(delta)) return false;
      _held += delta;
    }
    _written = nextWritten;
    return true;
  }

  /// 上传落盘成功：将实际写入字节数转入永久已用额度，释放多余预占（旧会话租约不再污染新会话额度）。
  void commit() {
    if (_settled) return;
    _settled = true;
    if (_quota._isCurrentGeneration(_generation)) {
      _quota._commit(heldBytes: _held, writtenBytes: _written);
    }
    _held = 0;
  }

  /// 上传中止或失败：释放全部在途预占额度（对应半截文件已删除；旧会话租约安全忽略）。
  void release() {
    if (_settled) return;
    _settled = true;
    if (_quota._isCurrentGeneration(_generation)) {
      _quota._release(_held);
    }
    _held = 0;
  }
}

/// Wi-Fi 传书会话级并发与流量额度管理器（P2-1）：
/// - 限制同时进行的上传请求数，防止无限并发撑爆磁盘与文件句柄；
/// - 原子预占（已知 `Content-Length`）+ 逐块实时扣减（`Transfer-Encoding: chunked`），
///   并发上传共享同一额度账本，无法通过并发绕过 [maxSessionBytes] 上限；
/// - 每次 [reset] 递增会话代际号，快速重启时旧会话的在途租约不会扣减新会话额度。
final class WifiSessionQuota {
  WifiSessionQuota({
    required this.maxSessionBytes,
    required this.maxConcurrentUploads,
  });

  final int maxSessionBytes;
  final int maxConcurrentUploads;

  int _generation = 0;
  int _committedBytes = 0;
  int _reservedBytes = 0;
  int _activeUploads = 0;

  int get generation => _generation;
  int get committedBytes => _committedBytes;
  int get reservedBytes => _reservedBytes;
  int get usedBytes => _committedBytes + _reservedBytes;
  int get remainingBytes => math.max(0, maxSessionBytes - usedBytes);
  int get activeUploads => _activeUploads;

  bool _isCurrentGeneration(int generation) => generation == _generation;

  bool tryEnterUpload() {
    if (_activeUploads >= maxConcurrentUploads) return false;
    _activeUploads++;
    return true;
  }

  void leaveUpload({int? generation}) {
    if (generation != null && generation != _generation) return;
    if (_activeUploads > 0) _activeUploads--;
  }

  /// 为单次流式写入创建额度租约；若预声明长度已超单文件或剩余会话额度则立即抛出 [WifiPayloadTooLargeException]。
  WifiQuotaLease beginWrite({required int perFileLimit, int? declaredLength}) {
    if (perFileLimit <= 0 || remainingBytes <= 0) {
      throw WifiPayloadTooLargeException(
        math.min(perFileLimit, remainingBytes),
      );
    }
    var initialReserved = 0;
    if (declaredLength != null) {
      if (declaredLength < 0 || declaredLength > perFileLimit) {
        throw WifiPayloadTooLargeException(perFileLimit);
      }
      if (!_tryReserve(declaredLength)) {
        throw WifiPayloadTooLargeException(remainingBytes);
      }
      initialReserved = declaredLength;
    }
    return WifiQuotaLease._(
      this,
      perFileLimit: perFileLimit,
      initialReserved: initialReserved,
      generation: _generation,
    );
  }

  bool _tryReserve(int bytes) {
    if (bytes <= 0) return true;
    if (_committedBytes + _reservedBytes + bytes > maxSessionBytes) {
      return false;
    }
    _reservedBytes += bytes;
    return true;
  }

  void _commit({required int heldBytes, required int writtenBytes}) {
    _reservedBytes = math.max(0, _reservedBytes - heldBytes);
    _committedBytes += writtenBytes;
  }

  void _release(int heldBytes) {
    _reservedBytes = math.max(0, _reservedBytes - heldBytes);
  }

  void reset() {
    _generation++;
    _committedBytes = 0;
    _reservedBytes = 0;
    _activeUploads = 0;
  }
}

/// 未提交暂存文件夹的生命周期与过期清理器（P2-1）：
/// 防止客户端中途断连或放弃提交后，暂存图片在整个会话期间滞留磁盘，
/// 并通过每文件夹的在途计数与提交互斥，避免单图上传与文件夹提交重叠。
final class WifiStagedFolderTracker {
  WifiStagedFolderTracker({required this.ttl, required DateTime Function() now})
    : _now = now;

  final Duration ttl;
  final DateTime Function() _now;
  final Map<String, DateTime> _lastTouched = <String, DateTime>{};
  final Map<String, int> _inFlight = <String, int>{};
  final Set<String> _committing = <String>{};

  bool _isBusy(String folder) =>
      (_inFlight[folder] ?? 0) > 0 || _committing.contains(folder);

  /// 尝试进入单图上传阶段；若该文件夹正在提交导入中则返回 `false`。
  bool tryEnterUpload(String folder) {
    if (_committing.contains(folder)) return false;
    _inFlight[folder] = (_inFlight[folder] ?? 0) + 1;
    _lastTouched[folder] = _now();
    return true;
  }

  /// 结束单图上传阶段。
  void leaveUpload(String folder) {
    final next = (_inFlight[folder] ?? 1) - 1;
    if (next <= 0) {
      _inFlight.remove(folder);
    } else {
      _inFlight[folder] = next;
    }
    if (!_committing.contains(folder)) {
      _lastTouched[folder] = _now();
    }
  }

  /// 尝试独占进入文件夹提交阶段；若仍有在途图片上传或重复提交正在进行，返回 `false`。
  bool tryBeginCommit(String folder) {
    if (_isBusy(folder)) return false;
    _committing.add(folder);
    _lastTouched[folder] = _now();
    return true;
  }

  /// 结束文件夹提交阶段并移除该文件夹的暂存跟踪记录。
  void endCommit(String folder) {
    _committing.remove(folder);
    _lastTouched.remove(folder);
  }

  Future<bool> abort(Directory? staging, String folder) async {
    if (_isBusy(folder)) return false;
    _lastTouched.remove(folder);
    if (staging == null) return false;
    final dir = Directory('${staging.path}/folders/$folder');
    if (!await dir.exists()) return false;
    await tryDeleteImportDir(dir);
    return true;
  }

  Future<int> sweepExpired(Directory? staging) async {
    if (staging == null || _lastTouched.isEmpty) return 0;
    final now = _now();
    final expired = <String>[
      for (final entry in _lastTouched.entries)
        if (!_isBusy(entry.key) && now.difference(entry.value) >= ttl)
          entry.key,
    ];
    var removed = 0;
    for (final folder in expired) {
      if (_isBusy(folder)) continue;
      _lastTouched.remove(folder);
      final dir = Directory('${staging.path}/folders/$folder');
      if (await dir.exists()) {
        await tryDeleteImportDir(dir);
        removed++;
      }
    }
    return removed;
  }

  void reset() {
    _lastTouched.clear();
    _inFlight.clear();
    _committing.clear();
  }
}
