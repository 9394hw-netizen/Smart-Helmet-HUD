import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Keep this wire limit aligned with SyncProtocol.maxMessageBytes in the app.
const _maxMessageBytes = 8 * 1024 * 1024;
const _maxClients = 128;
const _maxClientsPerAddress = 24;
const _maxRoomSize = 12;
final _roomId = RegExp(r'^[0-9a-f]{16}$');

class _RelayClient {
  final WebSocket socket;
  final String address;
  final trafficWindow = Stopwatch()..start();
  Timer? joinDeadline;
  String? room;
  String? deviceId;
  int messageCount = 0;
  int messageBytes = 0;

  _RelayClient(this.socket, this.address);

  bool acceptMessage(String text) {
    if (trafficWindow.elapsed >= const Duration(seconds: 10)) {
      trafficWindow.reset();
      messageCount = 0;
      messageBytes = 0;
    }
    messageCount++;
    if (messageCount > 120) return false;
    messageBytes += utf8.encode(text).length;
    return messageBytes <= 24 * 1024 * 1024;
  }
}

/// 啟動方式：dart run relay_server/bin/relay_server.dart --port 8788
/// 對外服務應由反向代理提供 TLS，並保留代理本身的請求與流量限制。
Future<void> main(List<String> args) async {
  var port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8788;
  for (var i = 0; i + 1 < args.length; i++) {
    if (args[i] == '--port') {
      port = int.tryParse(args[++i]) ?? port;
    }
  }
  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  stdout.writeln(
    '[SmartHelmetRelay] 已啟動於 ws://0.0.0.0:${server.port}/ws (健康檢查 /health)',
  );
  await serveRelay(server);
}

Future<void> serveRelay(HttpServer server) async {
  server.idleTimeout = const Duration(seconds: 30);
  final clients = <_RelayClient>{};
  final connectionsByAddress = <String, int>{};
  final rooms = <String, Map<String, _RelayClient>>{};

  void leave(_RelayClient client) {
    if (!clients.remove(client)) return;
    client.joinDeadline?.cancel();
    final count = (connectionsByAddress[client.address] ?? 1) - 1;
    if (count == 0) {
      connectionsByAddress.remove(client.address);
    } else {
      connectionsByAddress[client.address] = count;
    }
    final members = rooms[client.room];
    members?.remove(client.deviceId);
    if (members?.isEmpty == true) rooms.remove(client.room);
  }

  Future<void> disconnect(_RelayClient client, int code) async {
    client.joinDeadline?.cancel();
    try {
      await client.socket.close(code).timeout(const Duration(seconds: 2));
    } catch (_) {
      // The socket may already be closed by a peer, proxy or local shutdown.
    } finally {
      leave(client);
    }
  }

  void send(_RelayClient member, String text) {
    if (member.socket.readyState != WebSocket.open) return;
    try {
      member.socket.add(text);
    } catch (_) {
      unawaited(disconnect(member, WebSocketStatus.goingAway));
    }
  }

  void onMessage(_RelayClient client, Object? raw) {
    if (!clients.contains(client)) return;
    if (raw is! String) {
      unawaited(disconnect(client, WebSocketStatus.unsupportedData));
      return;
    }
    if (!client.acceptMessage(raw)) {
      unawaited(disconnect(client, WebSocketStatus.policyViolation));
      return;
    }

    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    final type = decoded['type'];
    if (type == 'relay_join') {
      final room = decoded['room'];
      final deviceId = decoded['deviceId'];
      if (room is! String ||
          !_roomId.hasMatch(room) ||
          deviceId is! String ||
          deviceId.trim().isEmpty ||
          deviceId.length > 128) {
        unawaited(disconnect(client, WebSocketStatus.policyViolation));
        return;
      }
      if (client.room != null) {
        if (client.room != room || client.deviceId != deviceId) {
          unawaited(disconnect(client, WebSocketStatus.policyViolation));
        }
        return;
      }
      final members = rooms[room];
      if ((members?.length ?? 0) >= _maxRoomSize ||
          (members?.containsKey(deviceId) ?? false)) {
        unawaited(disconnect(client, WebSocketStatus.policyViolation));
        return;
      }
      client.room = room;
      client.deviceId = deviceId;
      client.joinDeadline?.cancel();
      (rooms[room] ??= {})[deviceId] = client;
      return;
    }

    final members = rooms[client.room];
    if (members == null) return;
    if (type == 'relay_ping') {
      send(client, '{"type":"relay_pong"}');
      return;
    }
    if (type is! String ||
        decoded['v'] != 2 ||
        decoded['origin'] != client.deviceId) {
      return;
    }
    final target = decoded['target'];
    if (target == null) {
      for (final member in members.values.toList(growable: false)) {
        if (!identical(member, client)) send(member, raw);
      }
    } else if (target is String && target != client.deviceId) {
      final member = members[target];
      if (member != null) send(member, raw);
    }
  }

  try {
    await for (final req in server) {
      if (req.method == 'GET' && req.uri.path == '/health') {
        req.response
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'ok': true,
              'rooms': rooms.length,
              'clients': clients.length,
            }),
          );
        await req.response.close();
        continue;
      }

      if (req.uri.path != '/ws' ||
          !WebSocketTransformer.isUpgradeRequest(req)) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        continue;
      }
      // Use the actual socket address. Forwarded headers may be untrusted.
      final address = req.connectionInfo?.remoteAddress.address ?? '';
      if (clients.length >= _maxClients ||
          (connectionsByAddress[address] ?? 0) >= _maxClientsPerAddress) {
        req.response.statusCode = HttpStatus.serviceUnavailable;
        await req.response.close();
        continue;
      }

      final WebSocket socket;
      try {
        socket = await WebSocketTransformer.upgrade(
          req,
          maxPayloadLength: _maxMessageBytes,
          compression: CompressionOptions.compressionOff,
        );
      } catch (_) {
        continue;
      }
      socket.pingInterval = const Duration(seconds: 25);
      final client = _RelayClient(socket, address);
      clients.add(client);
      connectionsByAddress.update(
        address,
        (value) => value + 1,
        ifAbsent: () => 1,
      );
      client.joinDeadline = Timer(const Duration(seconds: 10), () {
        unawaited(disconnect(client, WebSocketStatus.policyViolation));
      });
      socket.listen(
        (raw) => onMessage(client, raw),
        onDone: () => leave(client),
        onError: (Object _) => leave(client),
        cancelOnError: true,
      );
    }
  } finally {
    await Future.wait(
      clients.toList().map(
        (client) => disconnect(client, WebSocketStatus.goingAway),
      ),
    );
  }
}
