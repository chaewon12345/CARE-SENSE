import 'package:flutter/material.dart';
import 'state/care_controller.dart';
import 'ui/app_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CareSenseApp());
}

class CareSenseApp extends StatefulWidget {
  const CareSenseApp({super.key});

  @override
  State<CareSenseApp> createState() => _CareSenseAppState();
}

class _CareSenseAppState extends State<CareSenseApp> {
  late final CareController controller;

  @override
  void initState() {
    super.initState();
    controller = CareController();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'CARE:SENSE',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff367C73)),
        scaffoldBackgroundColor: const Color(0xffF6F8F5),
        appBarTheme: const AppBarTheme(backgroundColor: Color(0xffF6F8F5),
            foregroundColor: Color(0xff203A35), elevation: 0),
        fontFamily: null,
        textTheme: const TextTheme(bodyMedium: TextStyle(color: Color(0xff243D38))),
      ),
      home: CareShell(controller: controller),
    );
  }
}
