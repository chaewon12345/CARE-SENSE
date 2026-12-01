/*
 * CARE:SENSE BLE link test (synthetic values ONLY)
 * Arduino-ESP32 BLEStream example (Arduino-ESP32 core with BLE.h/BLEStream).
 * Uses Nordic UART Service, whose UUIDs are prefilled in Flutter.
 * No wearable health signal is measured by this sketch.
 * Connect from Flutter and verify JSON parsing + BLE transport first.
 */
#include <Arduino.h>
#include <BLE.h>
#include <math.h>

BLEStream bleSerial;
uint32_t seq = 0;
uint32_t lastTick = 0;
String commandBuffer;

void setup() {
  Serial.begin(115200);
  pinMode(2, OUTPUT);
  digitalWrite(2, LOW);
  bleSerial.onConnect([](const BLEConnInfo &connInfo) {
    Serial.println("CARE:SENSE BLE connected");
  });
  bleSerial.onDisconnect([](const BLEConnInfo &connInfo, uint8_t reason) {
    Serial.println("CARE:SENSE BLE disconnected");
  });
  BTStatus result = bleSerial.begin("CARE-SENSE-01");
  if (!result) {
    Serial.printf("BLE start failed: %s\n", result.toString());
  } else {
    Serial.println("Advertise CARE-SENSE-01 (synthetic link test)");
  }
}

void loop() {
  while (bleSerial.available()) {
    const int ch = bleSerial.read();
    if (ch < 0) break;
    if (ch == '\n') {
      if (commandBuffer.indexOf("haptic_test") >= 0) {
        // Board LED only: safe transport confirmation. NO motor or child intervention.
        digitalWrite(2, HIGH);
        delay(150);
        digitalWrite(2, LOW);
        Serial.println("Manual test command received");
      }
      commandBuffer = "";
    } else if (commandBuffer.length() < 100) {
      commandBuffer += (char)ch;
    } else {
      commandBuffer = "";
    }
  }
  const uint32_t now = millis();
  if (now - lastTick >= 1000) {
    lastTick = now;
    const double phase = seq * 0.2;
    const float hr = 84 + 3 * sin(phase);
    const float eda = 2.10 + .12 * sin(phase + 0.5);
    const float acc = .045 + .010 * fabs(sin(phase));
    // 'synthetic:true' is mandatory for generated or replayed signals.
    char payload[256];
    snprintf(payload, sizeof(payload),
      "{\"seq\":%lu,\"uptime_ms\":%lu,\"synthetic\":true,"
      "\"hr_bpm\":%.1f,\"eda_us\":%.3f,\"acc_rms_g\":%.3f,"
      "\"hr_valid\":true,\"eda_valid\":true,\"acc_valid\":true}\n",
      (unsigned long)seq++, (unsigned long)now, hr, eda, acc);
    bleSerial.print(payload); // UART stream carries newline-delimited JSON
    Serial.print(payload);
  }
  delay(2);
}
