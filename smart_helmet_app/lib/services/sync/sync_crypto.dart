import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 跨裝置連動 v2 密碼學核心（PBKDF2-HMAC-SHA256 + 雙向隨機 Nonce 挑戰-回應 + Encrypt-then-MAC 端對端加密）
class SyncGroupKey {
  static const int _pbkdf2Iterations = 2000;
  static const String _kdfSaltPrefix = 'smart_helmet_hud_sync::v2::pbkdf2_salt';
  static final Random _secureRandom = Random.secure();

  final Uint8List masterKey;
  final String roomDigest;

  const SyncGroupKey._({required this.masterKey, required this.roomDigest});

  /// 從正規化後的群組配對碼派生 32-byte 群組主密鑰與 16 hex 公開房號
  factory SyncGroupKey.derive(String normalizedCode) {
    final clean = normalizedCode.trim().toUpperCase().replaceAll(
      RegExp(r'[^A-Z0-9]'),
      '',
    );
    if (clean.isEmpty) {
      return SyncGroupKey._(masterKey: Uint8List(32), roomDigest: '');
    }
    final key = _pbkdf2HmacSha256(
      password: utf8.encode(clean),
      salt: utf8.encode(_kdfSaltPrefix),
      iterations: _pbkdf2Iterations,
      keyLength: 32,
    );
    final roomBytes = Hmac(sha256, key).convert(utf8.encode('room_v2')).bytes;
    final roomHex = _bytesToHex(roomBytes.sublist(0, 8));
    return SyncGroupKey._(masterKey: key, roomDigest: roomHex);
  }

  /// 產生密碼學安全 16-byte 隨機 Nonce（32 hex 字元）
  static String generateNonceHex() {
    final bytes = Uint8List(16);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = _secureRandom.nextInt(256);
    }
    return _bytesToHex(bytes);
  }

  /// 檢驗 Nonce 格式是否合法（32 位小寫十六進位字元）
  static bool isValidNonceHex(Object? value) {
    return value is String && RegExp(r'^[0-9a-f]{32}$').hasMatch(value);
  }

  /// 計算綁定雙方裝置 ID 與雙向新鮮 Nonce 的一次性認證 MAC
  String computeAuthMac({
    required String originId,
    required String peerId,
    required String originNonce,
    required String peerNonce,
  }) {
    final msg =
        'auth_v2|$roomDigest|$originId|$peerId|$originNonce|$peerNonce';
    final digest = Hmac(sha256, masterKey).convert(utf8.encode(msg));
    return _bytesToHex(digest.bytes);
  }

  /// 常數時間比對認證 MAC（杜絕時序側通道攻擊）
  bool verifyAuthMac({
    required String originId,
    required String peerId,
    required String originNonce,
    required String peerNonce,
    required String receivedMac,
  }) {
    final expected = computeAuthMac(
      originId: originId,
      peerId: peerId,
      originNonce: originNonce,
      peerNonce: peerNonce,
    );
    return constantTimeEquals(expected, receivedMac);
  }

  /// 派生具領域隔離的 16 hex 雜湊識別碼（預設用於房號或分領域標籤）
  String deriveScopedDigest(String scope) {
    if (roomDigest.isEmpty) return '';
    if (scope == 'room') return roomDigest;
    final bytes = Hmac(
      sha256,
      masterKey,
    ).convert(utf8.encode('scope_v2|$scope')).bytes;
    return _bytesToHex(bytes.sublist(0, 8));
  }

  /// 由雙方完成挑戰-回應後的新鮮 Nonce 派生此次連線獨立的雙向分離端對端加解密器
  SyncSessionCipher deriveSessionCipher({
    required String localId,
    required String peerId,
    required String localNonce,
    required String peerNonce,
  }) {
    final localFirst = localId.compareTo(peerId) <= 0;
    final idLow = localFirst ? localId : peerId;
    final idHigh = localFirst ? peerId : localId;
    final nonceLow = localFirst ? localNonce : peerNonce;
    final nonceHigh = localFirst ? peerNonce : localNonce;

    final seedBytes = Hmac(sha256, masterKey)
        .convert(
          utf8.encode(
            'session_v2|$roomDigest|$idLow|$idHigh|$nonceLow|$nonceHigh',
          ),
        )
        .bytes;
    Uint8List deriveDirKey(String kind, String sender, String receiver) {
      return Uint8List.fromList(
        Hmac(
          sha256,
          seedBytes,
        ).convert(utf8.encode('${kind}_v2|$sender|$receiver')).bytes,
      );
    }

    return SyncSessionCipher(
      sendEncKey: deriveDirKey('enc', localId, peerId),
      sendMacKey: deriveDirKey('mac', localId, peerId),
      recvEncKey: deriveDirKey('enc', peerId, localId),
      recvMacKey: deriveDirKey('mac', peerId, localId),
    );
  }

  static bool constantTimeEquals(String a, String b) {
    final ba = utf8.encode(a);
    final bb = utf8.encode(b);
    if (ba.length != bb.length) return false;
    var diff = 0;
    for (var i = 0; i < ba.length; i++) {
      diff |= ba[i] ^ bb[i];
    }
    return diff == 0;
  }

  static Uint8List _pbkdf2HmacSha256({
    required List<int> password,
    required List<int> salt,
    required int iterations,
    required int keyLength,
  }) {
    final hmac = Hmac(sha256, password);
    const hashLen = 32;
    final blockCount = (keyLength + hashLen - 1) ~/ hashLen;
    final out = BytesBuilder(copy: false);

    for (var block = 1; block <= blockCount; block++) {
      final blockInput = Uint8List(salt.length + 4);
      blockInput.setRange(0, salt.length, salt);
      blockInput[salt.length] = (block >> 24) & 0xFF;
      blockInput[salt.length + 1] = (block >> 16) & 0xFF;
      blockInput[salt.length + 2] = (block >> 8) & 0xFF;
      blockInput[salt.length + 3] = block & 0xFF;

      var u = Uint8List.fromList(hmac.convert(blockInput).bytes);
      final t = Uint8List.fromList(u);
      for (var iter = 1; iter < iterations; iter++) {
        u = Uint8List.fromList(hmac.convert(u).bytes);
        for (var j = 0; j < hashLen; j++) {
          t[j] ^= u[j];
        }
      }
      out.add(t);
    }
    return Uint8List.fromList(out.takeBytes().sublist(0, keyLength));
  }

  static String _bytesToHex(List<int> bytes) {
    final buf = StringBuffer();
    for (final b in bytes) {
      buf.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }
}

/// 單一會話端對端加解密器（Encrypt-then-MAC：HMAC-SHA256-CTR + HMAC-SHA256 驗證 + 64 格滑動防重放視窗）
class SyncSessionCipher {
  static final Random _secureRandom = Random.secure();
  static const int _replayWindowSize = 64;

  final Uint8List _sendEncKey;
  final Uint8List _sendMacKey;
  final Uint8List _recvEncKey;
  final Uint8List _recvMacKey;
  int _sendSeq = 0;
  int _highestRecvSeq = 0;
  final Set<int> _seenRecentSeqs = {};

  SyncSessionCipher({
    required Uint8List sendEncKey,
    required Uint8List sendMacKey,
    required Uint8List recvEncKey,
    required Uint8List recvMacKey,
  }) : _sendEncKey = Uint8List.fromList(sendEncKey),
       _sendMacKey = Uint8List.fromList(sendMacKey),
       _recvEncKey = Uint8List.fromList(recvEncKey),
       _recvMacKey = Uint8List.fromList(recvMacKey);

  /// 將內部業務封包加密為 v2 密文載荷（中繼站與竊聽者無法得知內容與訊息類型）
  Map<String, dynamic> encryptPayload({
    required String originId,
    String? targetId,
    required Map<String, dynamic> plaintextJson,
  }) {
    final seq = ++_sendSeq;
    final iv = Uint8List(12);
    for (var i = 0; i < iv.length; i++) {
      iv[i] = _secureRandom.nextInt(256);
    }
    final plainBytes = Uint8List.fromList(utf8.encode(jsonEncode(plaintextJson)));
    final cipherBytes = _xorKeystream(plainBytes, iv, seq, _sendEncKey);
    final ivB64 = base64Encode(iv);
    final ctB64 = base64Encode(cipherBytes);
    final tagHex = _computeTag(
      macKey: _sendMacKey,
      originId: originId,
      targetId: targetId,
      seq: seq,
      ivB64: ivB64,
      ctB64: ctB64,
    );
    return {'seq': seq, 'iv': ivB64, 'ct': ctB64, 'tag': tagHex};
  }

  /// 驗證完整性標籤與滑動防重放視窗後解密回內部業務 JSON；任何竄改或重放皆回傳 null
  Map<String, dynamic>? decryptPayload({
    required String originId,
    String? targetId,
    required Map<String, dynamic> encPayload,
  }) {
    final seq = encPayload['seq'];
    final ivB64 = encPayload['iv'];
    final ctB64 = encPayload['ct'];
    final tagHex = encPayload['tag'];
    if (seq is! int ||
        seq <= 0 ||
        ivB64 is! String ||
        ctB64 is! String ||
        tagHex is! String ||
        tagHex.length != 64) {
      return null;
    }

    // 1. 先驗證 MAC（未驗過前不解密、不更新重放視窗）
    final expectedTag = _computeTag(
      macKey: _recvMacKey,
      originId: originId,
      targetId: targetId,
      seq: seq,
      ivB64: ivB64,
      ctB64: ctB64,
    );
    if (!SyncGroupKey.constantTimeEquals(expectedTag, tagHex)) {
      return null;
    }

    // 2. 滑動視窗防重放保護（拒絕重複 seq 與過舊封包）
    if (!_acceptReplaySeq(seq)) {
      return null;
    }

    // 3. 解密並解析內部業務 JSON
    try {
      final iv = base64Decode(ivB64);
      if (iv.length != 12) return null;
      final cipherBytes = base64Decode(ctB64);
      final plainBytes = _xorKeystream(cipherBytes, iv, seq, _recvEncKey);
      final decoded = jsonDecode(utf8.decode(plainBytes));
      if (decoded is! Map<String, dynamic>) return null;
      return decoded;
    } catch (_) {
      return null;
    }
  }

  bool _acceptReplaySeq(int seq) {
    if (seq > _highestRecvSeq) {
      _highestRecvSeq = seq;
      _seenRecentSeqs.add(seq);
      _seenRecentSeqs.removeWhere(
        (seen) => seen <= _highestRecvSeq - _replayWindowSize,
      );
      return true;
    }
    if (seq <= _highestRecvSeq - _replayWindowSize) {
      return false;
    }
    return _seenRecentSeqs.add(seq);
  }

  String _computeTag({
    required Uint8List macKey,
    required String originId,
    required String? targetId,
    required int seq,
    required String ivB64,
    required String ctB64,
  }) {
    final authInput = 'enc_v2|$originId|${targetId ?? ''}|$seq|$ivB64|$ctB64';
    final digest = Hmac(sha256, macKey).convert(utf8.encode(authInput));
    return SyncGroupKey._bytesToHex(digest.bytes);
  }

  Uint8List _xorKeystream(
    Uint8List input,
    Uint8List iv,
    int seq,
    Uint8List encKey,
  ) {
    final out = Uint8List(input.length);
    final hmac = Hmac(sha256, encKey);
    final blockInput = Uint8List(iv.length + 8);
    blockInput.setRange(0, iv.length, iv);
    blockInput[iv.length] = (seq >> 24) & 0xFF;
    blockInput[iv.length + 1] = (seq >> 16) & 0xFF;
    blockInput[iv.length + 2] = (seq >> 8) & 0xFF;
    blockInput[iv.length + 3] = seq & 0xFF;

    var offset = 0;
    var blockIndex = 0;
    while (offset < input.length) {
      blockInput[iv.length + 4] = (blockIndex >> 24) & 0xFF;
      blockInput[iv.length + 5] = (blockIndex >> 16) & 0xFF;
      blockInput[iv.length + 6] = (blockIndex >> 8) & 0xFF;
      blockInput[iv.length + 7] = blockIndex & 0xFF;
      final ks = hmac.convert(blockInput).bytes;
      final remain = input.length - offset;
      final chunk = remain < ks.length ? remain : ks.length;
      for (var i = 0; i < chunk; i++) {
        out[offset + i] = input[offset + i] ^ ks[i];
      }
      offset += chunk;
      blockIndex++;
    }
    return out;
  }
}
