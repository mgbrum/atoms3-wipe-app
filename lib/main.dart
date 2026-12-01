import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';

void main() {
  runApp(const MasterKeyApp());
}

class MasterKeyApp extends StatelessWidget {
  const MasterKeyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Master_Key',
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
  final StringBuffer logBuffer = StringBuffer("Aguardando conexao com Master_Key...\n");
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _cmdController = TextEditingController();

  void _adicionarLog(String texto, {bool comHora = false}) {
    if (!mounted) return;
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

  Future<void> _alternarConexao(bool ligar) async {
    if (!ligar) {
      await _desconectarBLE();
      return;
    }

    final ok = await _pedirPermissoes();
    if (!ok) {
      _adicionarLog("\n[ERRO] Permissoes de Bluetooth/Localizacao negadas.\n", comHora: true);
      return;
    }

    setState(() => isScanning = true);
    _adicionarLog("\nBuscando dispositivo Master_Key / AtomS3...\n", comHora: true);

    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));

    scanSub?.cancel();
    scanSub = FlutterBluePlus.scanResults.listen((results) async {
      for (final r in results) {
        final nome = r.device.platformName;
        if (nome.contains("Master_Key") || nome.contains("AtomS3")) {
          await FlutterBluePlus.stopScan();
          if (mounted) setState(() => isScanning = false);
          await _conectarDispositivo(r.device);
          break;
        }
      }
    });

    Future.delayed(const Duration(seconds: 8), () {
      if (mounted && isScanning && !isConnected) {
        setState(() => isScanning = false);
        _adicionarLog("[AVISO] Dispositivo nao encontrado. Verifique se o hardware esta ligado.\n", comHora: true);
      }
    });
  }

  Future<void> _conectarDispositivo(BluetoothDevice device) async {
    try {
      _adicionarLog("Pareando com ${device.platformName}...\n", comHora: true);
      await device.connect(autoConnect: false);
      connectedDevice = device;

      connSub?.cancel();
      connSub = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.disconnected && mounted) {
          setState(() {
            isConnected = false;
            isScanning = false;
            rxCharacteristic = null;
          });
          _adicionarLog("\n[BLE] Desconectado.\n", comHora: true);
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

      if (mounted) setState(() => isConnected = true);
      _adicionarLog("Pareado com sucesso!\n", comHora: true);
    } catch (e) {
      if (mounted) setState(() => isConnected = false);
      _adicionarLog("[ERRO BLE] $e\n", comHora: true);
    }
  }

  Future<void> _desconectarBLE() async {
    await FlutterBluePlus.stopScan();
    await connectedDevice?.disconnect();
    if (mounted) {
      setState(() {
        isConnected = false;
        isScanning = false;
      });
    }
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
        title: const Text("Confirmar Sanitizacao", style: TextStyle(color: Colors.white)),
        content: const Text(
          "Deseja iniciar a sanitizacao REAL no switch Datacom conectado via RS-232? Esta acao apagara a startup-config e reiniciara o equipamento.",
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Cancelar", style: TextStyle(color: Colors.white70)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red[700],
              foregroundColor: Colors.white,
            ),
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
      final arquivo = File("${dir.path}/relatorio_Master_Key_${DateTime.now().millisecondsSinceEpoch}.txt");
      final cabecalho = "RELATORIO DE SANITIZACAO - MASTER_KEY\n"
          "Data/Hora: ${DateTime.now()}\n"
          "--------------------------------------------------\n";
      await arquivo.writeAsString(cabecalho + logBuffer.toString());
      await Share.shareXFiles([XFile(arquivo.path)], text: "Relatorio de Sanitizacao Master_Key");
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
    final bool chaveLigada = isConnected || isScanning;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        backgroundColor: const Color(0xFF1E293B),
        elevation: 1,
        titleSpacing: 14,
        title: const Row(
          children: [
            Icon(Icons.vpn_key_rounded, color: Color(0xFF38BDF8), size: 22),
            SizedBox(width: 8),
            Text(
              "Master_Key",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 19, color: Colors.white),
            ),
          ],
        ),
        actions: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                isConnected ? "Pareado" : (isScanning ? "Buscando" : "Off"),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isConnected ? Colors.greenAccent : Colors.white70,
                ),
              ),
              Transform.scale(
                scale: 0.85,
                child: Switch(
                  value: chaveLigada,
                  activeColor: Colors.greenAccent,
                  activeTrackColor: Colors.green.withOpacity(0.45),
                  inactiveThumbColor: Colors.grey[400],
                  inactiveTrackColor: Colors.white12,
                  onChanged: (val) => _alternarConexao(val),
                ),
              ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.share, color: Colors.white, size: 21),
            tooltip: "Exportar Relatorio .txt",
            onPressed: _exportarRelatorio,
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: isConnected ? () => _enviarComando("simular") : null,
                      icon: const Icon(Icons.play_arrow, size: 19),
                      label: const Text("Simular", style: TextStyle(fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.amber[800],
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: Colors.white10,
                        disabledForegroundColor: Colors.white38,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: isConnected ? _confirmarWipeReal : null,
                      icon: const Icon(Icons.delete_forever, size: 19),
                      label: const Text("Wipe Real", style: TextStyle(fontWeight: FontWeight.bold)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.red[700],
                        foregroundColor: Colors.white,
                        disabledBackgroundColor: Colors.white10,
                        disabledForegroundColor: Colors.white38,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton(
                    onPressed: isConnected ? () => _enviarComando("rearmar") : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF475569),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.white10,
                      disabledForegroundColor: Colors.white38,
                      padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 12),
                    ),
                    child: const Icon(Icons.refresh, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _cmdController,
                      enabled: isConnected,
                      style: const TextStyle(color: Colors.white, fontSize: 13.5),
                      decoration: InputDecoration(
                        hintText: "Comando manual (ex: show version)",
                        hintStyle: const TextStyle(color: Colors.white38, fontSize: 13),
                        filled: true,
                        fillColor: const Color(0xFF1E293B),
                        isDense: true,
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
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF2563EB),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: Colors.white10,
                      disabledForegroundColor: Colors.white38,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    ),
                    child: const Text("Enviar"),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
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
                        fontSize: 12,
                        color: Color(0xFF38BDF8),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton.icon(
                    onPressed: () => setState(() => logBuffer.clear()),
                    icon: const Icon(Icons.cleaning_services, size: 17, color: Colors.white70),
                    label: const Text("Limpar Terminal", style: TextStyle(color: Colors.white70, fontSize: 12.5)),
                  ),
                  ElevatedButton.icon(
                    onPressed: _exportarRelatorio,
                    icon: const Icon(Icons.download, size: 17),
                    label: const Text("Salvar .txt", style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF2563EB),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}