/*
 * CARE:SENSE sensor integration STARTER — engineering test only.
 * Arduino-ESP32 BLEStream + SparkFun MAX3010x + Adafruit MPU6050.
 * HR is estimated by beat detection; not clinical quality.
 * GSR is kept INVALID until HW1 verifies the actual module calibration.
 * Update wiring/pins and examine quality before wearing.
 * Never use to make safety-critical decisions about a child.
 */
#include <Arduino.h>
#include <Wire.h>
#include <BLE.h>
#include <MAX30105.h>
#include <heartRate.h>
#include <Adafruit_MPU6050.h>
#include <Adafruit_Sensor.h>
#include <math.h>

BLEStream bleSerial;
MAX30105 ppg;
Adafruit_MPU6050 imu;
constexpr int GSR_PIN = 34; // classic ESP32 ADC1; confirm your board
constexpr int LED_PIN = 2;

// HW1 must provide a calibration method specific to the GSR analog front end.
// There is NO universal 'ADC count -> microSiemens' conversion.
constexpr bool EDA_CALIBRATED = false;
constexpr float EDA_GAIN_US_PER_ADC = 0.0f;
constexpr float EDA_OFFSET_US = 0.0f;

bool ppgReady = false;
bool imuReady = false;
uint32_t seq = 0;
uint32_t lastPpgTime = 0, lastImuTime = 0, lastGsrTime = 0;
uint32_t lastReport = 0, lastBeatAt = 0;
float lastBpm = NAN;
float gravX = 0, gravY = 0, gravZ = 9.81f;
double dynSumSq = 0;
int dynCount = 0, rawGsrSum = 0, gsrCount = 0;
String inputLine;

void setup() {
  Serial.begin(115200);
  pinMode(LED_PIN, OUTPUT);
  Wire.begin(21, 22); // classic ESP32 defaults; check HW1 wiring
  if (ppg.begin(Wire, I2C_SPEED_FAST)) {
    // Optional SparkFun setup: 100Hz, IR + red. Must validate waveform quality.
    ppg.setup(0x1F, 4, 2, 100, 411, 4096);
    ppgReady = true;
  } else { Serial.println("ERROR: MAX30102 not found"); }
  if (imu.begin(0x68, &Wire)) {
    imu.setAccelerometerRange(MPU6050_RANGE_8_G);
    imu.setGyroRange(MPU6050_RANGE_500_DEG);
    imu.setFilterBandwidth(MPU6050_BAND_21_HZ);
    imuReady = true;
  } else { Serial.println("ERROR: MPU6050 not found"); }
  analogReadResolution(12);
  BTStatus result = bleSerial.begin("CARE-SENSE-01");
  if (!result) Serial.printf("BLE error: %s\n", result.toString());
}

void samplePPG(uint32_t now) {
  if (!ppgReady || now - lastPpgTime < 10) return;
  lastPpgTime = now;
  const long ir = ppg.getIR();
  if (ir < 30000) { lastBpm = NAN; return; } // contact threshold: sensor-specific test only
  if (checkForBeat(ir)) {
    if (lastBeatAt > 0) {
      const float bpm = 60000.0f / (now - lastBeatAt);
      if (bpm >= 40 && bpm <= 200) lastBpm = bpm;
    }
    lastBeatAt = now;
  }
  if (now - lastBeatAt > 3500) lastBpm = NAN;
}

void sampleIMU(uint32_t now) {
  if (!imuReady || now - lastImuTime < 10) return;
  lastImuTime = now;
  sensors_event_t a, g, t;
  imu.getEvent(&a, &g, &t);
  // Gravity removal for illustrative dynamic acceleration RMS.
  // Validate smoothing time constant/units against a reference before use.
  gravX = .92f * gravX + .08f * a.acceleration.x;
  gravY = .92f * gravY + .08f * a.acceleration.y;
  gravZ = .92f * gravZ + .08f * a.acceleration.z;
  const float dx = a.acceleration.x - gravX;
  const float dy = a.acceleration.y - gravY;
  const float dz = a.acceleration.z - gravZ;
  dynSumSq += (dx*dx + dy*dy + dz*dz) / (9.80665 * 9.80665);
  dynCount++;
}

void sampleEDA(uint32_t now) {
  if (now - lastGsrTime < 31) return; // ~32Hz
  lastGsrTime = now;
  const int raw = analogRead(GSR_PIN);
  rawGsrSum += raw;
  gsrCount++;
}

void emit(uint32_t now) {
  const bool hrOK = ppgReady && isfinite(lastBpm) && now - lastBeatAt < 3500;
  const bool accOK = imuReady && dynCount > 0;
  const bool edaOK = EDA_CALIBRATED && gsrCount > 0;
  const int edaAdc = gsrCount ? rawGsrSum / gsrCount : -1;
  const float edaUs = edaOK ? EDA_GAIN_US_PER_ADC * edaAdc + EDA_OFFSET_US : NAN;
  const float accRms = accOK ? sqrt(dynSumSq / dynCount) : NAN;
  const String hrText = hrOK ? String(lastBpm, 1) : "null";
  const String edaText = edaOK && isfinite(edaUs) && edaUs >= 0 ? String(edaUs, 3) : "null";
  const String accText = accOK ? String(accRms, 3) : "null";
  String message = "{\"seq\":" + String(seq++) + ",\"uptime_ms\":" + String(now);
  message += ",\"synthetic\":false,\"hr_bpm\":" + hrText;
  message += ",\"eda_us\":" + edaText;
  message += ",\"acc_rms_g\":" + accText;
  message += ",\"gsr_adc_debug\":" + String(edaAdc);
  message += ",\"hr_valid\":" + String(hrOK ? "true" : "false");
  message += ",\"eda_valid\":" + String(edaOK && isfinite(edaUs) && edaUs >= 0 ? "true" : "false");
  message += ",\"acc_valid\":" + String(accOK ? "true" : "false") + "}\n";
  bleSerial.print(message);
  Serial.print(message);
  dynSumSq = 0; dynCount = 0; rawGsrSum = 0; gsrCount = 0;
}

void loop() {
  const uint32_t now = millis();
  samplePPG(now);
  sampleIMU(now);
  sampleEDA(now);
  if (now - lastReport >= 1000) {
    lastReport = now;
    emit(now);
  }
  // Manual diagnostic command: board LED, not a vibration command on the child.
  while (bleSerial.available()) {
    const int ch = bleSerial.read();
    if (ch < 0) break;
    if (ch == '\n') {
      if (inputLine.indexOf("haptic_test") >= 0) {
        digitalWrite(LED_PIN, HIGH); delay(100); digitalWrite(LED_PIN, LOW);
      }
      inputLine = "";
    } else if (inputLine.length() < 100) inputLine += (char)ch;
    else inputLine = "";
  }
}
