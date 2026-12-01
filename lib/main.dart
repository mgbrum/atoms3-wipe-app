import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

void main() {
  runApp(const AtomS3WipeApp());
}

class AtomS3WipeApp extends StatelessWidget {
  const AtomS3WipeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AtomS3 WipeConsole',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF2563EB),
          secondary: Color(0xFF38BDF8),
        ),
      ),
      home: const ConsoleHomePage(),
    );
  }
}

class ConsoleHomePage extends StatefulWidget {
  const ConsoleHomePage({super.key});

  @override
  State<ConsoleHomePage> createState() => _ConsoleHomePageState();
}

class _ConsoleHomePageState extends State<ConsoleHomePage> {
  static const String serviceUuid = "6e400001-b5a3-f393-e0a9-e50e24dcca9e";
  static const String rxCharUuid  = "6e400002-b5a3-f393-e0a9-e50e24dcca9e";
  static const String txCharUuid  = "6e400003-b5a3-f393-e0a9-e50e24dcca9e";

  BluetoothDevice? connectedDevice;
  BluetoothCharacteristic? rxCharacteristic;
  BluetoothCharacteristic? txCharacteristic;

  StreamSubscription<List<ScanResult>>? scanSub;
  StreamSubscription<BluetoothConnectionState>? connSub;
  StreamSubscription<List<int>>? notifySub;

  bool isScanning = false;
  bool isConnected = false;
  String statusTexto = "Desconectado";
  final StringBuffer logBuffer = StringBuffer("Aguardando conexao com AtomS3-WipeConsole...\n");
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _cmdController = TextEditingController();

  void _adicionarLog(String texto, {bool comHora = false}) {
    setState(() {
      if (comHora) {
        final now = DateTime.now();
        final hora = "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}";
        logBuffer.write("[$hora] $texto");
      } else {
        logBuffer.write(texto);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  Future<bool> _pedirPermissoes() async {
    final statuses = await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.location,
    ].request();

    return statuses.values.every((s) => s.isGranted || s.isLimited);
  }

  Future<void> _conectarBLE() async {
    final ok = await _pedirPermissoes();
    if (!ok) {
      _adicionarLog("\n[ERRO] Permissoes de Bluetooth/Localizacao negadas.\n", comHora: true);
      return;
    }

    setState(() {
      isScanning = true;
      statusTexto = "Procurando AtomS3-WipeConsole...";
    });
    _adicionarLog("\nBuscando AtomS3-WipeConsole via BLE...\n", comHora: true);

    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));

    scanSub?.cancel();
    scanSub = FlutterBluePlus.scanResults.listen((results) async {
      for (final r in results) {
        final nome = r.device.platformName;
        if (nome.contains("AtomS3")) {
          await FlutterBluePlus.stopScan();
          setState(() => isScanning = false);
          await _conectarDispositivo(r.device);
          break;
        }
      }
    });

    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && isScanning && !isConnected) {
        setState(() {
          isScanning = false;
          statusTexto = "Dispositivo nao encontrado";
        });
        _adicionarLog("[AVISO] Nenhum AtomS3 encontrado. Verifique se o LED esta aceso.\n", comHora: true);
      }
    });
  }

  Future<void> _conectarDispositivo(BluetoothDevice device) async {
    try {
      setState(() { statusTexto = "Conectando a ${device.platformName}..."; });
      await device.connect(autoConnect: false);
      connectedDevice = device;

      connSub?.cancel();
      connSub = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected && mounted) {
          setState(() {
            isConnected = false;
            statusTexto = "Desconectado";
            rxCharacteristic = null;
          });
          _adicionarLog("\n[BLE] Dispositivo desconectado.\n", comHora: true);
        }
      });

      final services = await device.discoverServices();
      for (final s in services) {
        if (s.uuid.toString().toLowerCase() == serviceUuid) {
          for (final c in s.characteristics) {
            final uuid = c.uuid.toString().toLowerCase();
            if (uuid == rxCharUuid) rxCharacteristic = c;
            if (uuid == txCharUuid) txCharacteristic = c;
          }
        }
      }

      if (txCharacteristic != null) {
        await txCharacteristic!.setNotifyValue(true);
        notifySub?.cancel();
        notifySub = txCharacteristic!.onValueReceived.listen((value) {
          final texto = utf8.decode(value, allowMalformed: true);
          _adicionarLog(texto);
        });
      }

      setState(() {
        isConnected = true;
        statusTexto = "Conectado: ${device.platformName}";
      });
      _adicionarLog("Conectado com sucesso ao ${device.platformName}!\n", comHora: true);
    } catch (e) {
      setState(() {
        isConnected = false;
        statusTexto = "Falha na conexao";
      });
      _adicionarLog("[ERRO BLE] $e\n", comHora: true);
    }
  }

  Future<void> _desconectarBLE() async {
    await connectedDevice?.disconnect();
  }

  Future<void> _enviarComando(String cmd) async {
    if (rxCharacteristic == null) return;
    try {
      await rxCharacteristic!.write(utf8.encode("$cmd\n"), withoutResponse: false);
      _adicionarLog("\n> Comando enviado: $cmd\n", comHora: true);
    } catch (e) {
      _adicionarLog("\n[ERRO ENVIO] $e\n", comHora: true);
    }
  }

  Future<void> _confirmarWipeReal() async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E293B),
        title: const Text("Confirmar Sanitizacao"),
        content: const Text(
          "Deseja iniciar a sanitizacao REAL no switch Datacom conectado via RS-232? Esta acao apagara a startup-config e reiniciara o equipamento.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("Cancelar")),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text("Executar Wipe"),
          ),
        ],
      ),
    );

    if (confirmar == true) {
      await _enviarComando("wipe");
    }
  }

  Future<void> _exportarRelatorio() async {
    try {
      final dir = await getTemporaryDirectory();
      final arquivo = File("${dir.path}/relatorio_sanitizacao_${DateTime.now().millisecondsSinceEpoch}.txt");
      final cabecalho = "RELATORIO DE SANITIZACAO - ATOMS3 WIPECONSOLE\n"
          "Data/Hora: ${DateTime.now()}\n"
          "--------------------------------------------------\n";
      await arquivo.writeAsString(cabecalho + logBuffer.toString());
      await Share.shareXFiles([XFile(arquivo.path)], text: "Relatorio de Sanitizacao Datacom");
    } catch (e) {
      _adicionarLog("\n[ERRO EXPORTAR] $e\n", comHora: true);
    }
  }

  @override
  void dispose() {
    scanSub?.cancel();
    connSub?.cancel();
    notifySub?.cancel();
    connectedDevice?.disconnect();
    _scrollController.dispose();
    _cmdController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("AtomS3 WipeConsole"),
        backgroundColor: const Color(0xFF1E293B),
        actions: [
          IconButton(
            icon: const Icon(Icons.share),
            tooltip: "Exportar Relatorio .txt",
            onPressed: _exportarRelatorio,
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF1E293B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF334155)),
              ),
              child: Row(
                children: [
                  Icon(
                    isConnected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
                    color: isConnected ? Colors.greenAccent : Colors.redAccent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      statusTexto,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  ElevatedButton(
                    onPressed: isScanning
                        ? null
                        : (isConnected ? _desconectarBLE : _conectarBLE),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isConnected ? Colors.grey[700] : const Color(0xFF2563EB),
                    ),
                    child: Text(isConnected ? "Desconectar" : (isScanning ? "Buscando..." : "Conectar")),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: isConnected ? () => _enviarComando("simular") : null,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text("Simular"),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.amber[800],
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: isConnected ? _confirmarWipeReal : null,
                    icon: const Icon(Icons.delete_forever),
                    label: const Text("Wipe Real"),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red[700],
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: isConnected ? () => _enviarComando("rearmar") : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF475569),
                    padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
                  ),
                  child: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _cmdController,
                    enabled: isConnected,
                    decoration: InputDecoration(
                      hintText: "Comando manual (ex: show version)",
                      filled: true,
                      fillColor: const Color(0xFF1E293B),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                    onSubmitted: (val) {
                      if (val.trim().isNotEmpty) {
                        _enviarComando(val.trim());
                        _cmdController.clear();
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: isConnected
                      ? () {
                          final val = _cmdController.text.trim();
                          if (val.isNotEmpty) {
                            _enviarComando(val);
                            _cmdController.clear();
                          }
                        }
                      : null,
                  child: const Text("Enviar"),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFF020617),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFF334155)),
                ),
                child: SingleChildScrollView(
                  controller: _scrollController,
                  child: SelectableText(
                    logBuffer.toString(),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12.5,
                      color: Color(0xFF38BDF8),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton.icon(
                  onPressed: () => setState(() => logBuffer.clear()),
                  icon: const Icon(Icons.cleaning_services, size: 18),
                  label: const Text("Limpar Terminal"),
                ),
                ElevatedButton.icon(
                  onPressed: _exportarRelatorio,
                  icon: const Icon(Icons.download, size: 18),
                  label: const Text("Salvar / Compartilhar .txt"),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
