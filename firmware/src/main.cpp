// 자폐아동 이상행동 예측 웨어러블 — HW2 펌웨어 v0.3 (채원)
// 센서: MAX30102(PPG 100Hz) / MPU6050(가속도 100Hz, ±8g) / GSR(ADC 32Hz)
// 출력: 시리얼 CSV(115200) + BLE notify(100ms마다 바이너리 패킷) + (선택) SD카드
// 명령: 시리얼 줄 입력 또는 BLE write — packet_format.md 참고
//
// 타이밍 원칙: delay() 루프 안 씀.
//  - PPG 행 타이밍 = MAX30102 내부 100Hz 클럭 (FIFO에서 5ms마다 꺼냄 → 샘플 간격이 흔들리지 않음)
//  - GSR = esp_timer 하드웨어 타이머 31.25ms 주기 → FreeRTOS 태스크 깨움
//  - CSV/BLE/명령 처리는 별도 태스크 (출력이 느려도 샘플링에 영향 없음)

#include <Arduino.h>
#include <Wire.h>
#include "MAX30105.h"
#include <Adafruit_MPU6050.h>
#include <Adafruit_Sensor.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLE2902.h>
#include "esp_timer.h"

#define USE_SD 0          // SD카드 모듈 달면 1로
#if USE_SD
#include <SPI.h>
#include <SD.h>
#endif

// ================= 핀 (하연이 핀맵과 맞출 것) =================
const int SDA_PIN   = 21;
const int SCL_PIN   = 22;   // 장치 안 잡히면 23으로 자동 재시도
const int GSR_PIN   = 34;   // 하연이 코드 기준 GPIO34 (ADC1이라 BLE 켜도 OK)
const int VIB_PIN   = 25;   // ★ 임시. 진동모터 구동 회로 핀
const int LED_PIN   = 26;   // ★ 임시. 보호자용 LED
const int EVENT_BTN = 0;    // 보드의 BOOT 버튼 = 이벤트 표시 버튼
const int SD_CS     = 5;    // SD 쓸 때만 (SCK18 MISO19 MOSI23)

const uint32_t SERIAL_BAUD   = 115200;   // 맥 USB칩이 921600에서 글자 깨져서 낮춤 (100Hz CSV는 115200으로 충분)
volatile uint32_t fingerMin = 10000;   // IR이 이보다 작으면 손가락 없음 (우리 센서는 손가락 없이도 ~44000이라 낮춤, F명령으로 변경)
const float MIN_PROM = 100;            // 봉우리 최소 높이(raw count) — 손가락 없을 때 잡음(±20)을 맥박으로 착각하지 않게
uint8_t ledAmpIR = 0x1F;               // MAX30102 IR LED 전류 (0x00~0xFF, 0x1F≈6.4mA)

// BLE UUID (우리 팀 전용으로 만든 값)
#define SVC_UUID  "7a1e0001-5a1d-4c3b-9e2f-1b2c3d4e5f60"
#define DATA_UUID "7a1e0002-5a1d-4c3b-9e2f-1b2c3d4e5f60"
#define CMD_UUID  "7a1e0003-5a1d-4c3b-9e2f-1b2c3d4e5f60"

// ================= 공유 데이터 =================
struct Row {
  uint32_t t_ms;
  uint32_t ppg;
  float ax, ay, az;   // g
  int32_t gsr;        // -1 = 이번 행엔 GSR 샘플 없음
  int16_t ibi;        // 0 = 없음, 양수 = 정상 IBI, 음수 = 잡음 의심 IBI
  uint8_t event;
};

QueueHandle_t rowQ, cmdQ;
TaskHandle_t gsrTaskH;
MAX30105 ppg;
Adafruit_MPU6050 mpu;
bool hasPPG = false, hasIMU = false;

portMUX_TYPE gsrMux = portMUX_INITIALIZER_UNLOCKED;
volatile int32_t gsrLatest = -1;
volatile bool gsrNew = false;
volatile int64_t gsrDtMin = INT64_MAX, gsrDtMax = 0;

volatile uint8_t pendingEvent = 0;
volatile int pendingAmp = -1;
volatile uint32_t dropCount = 0;
volatile bool csvOn = true;

BLECharacteristic* dataChar = nullptr;
BLEServer* bleServer = nullptr;
volatile bool bleConnected = false;
esp_timer_handle_t vibTimer;
#if USE_SD
File logFile;
#endif

// ================= 필터 / IBI 검출 =================
struct Biquad {   // RBJ 2차 필터, transposed DF-II
  float b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0, z1 = 0, z2 = 0;
  void design(bool high, float fc, float fs, float q) {
    float w = 2 * PI * fc / fs, c = cosf(w), al = sinf(w) / (2 * q), a0 = 1 + al;
    if (high) { b0 = (1 + c) / 2 / a0; b1 = -(1 + c) / a0; }
    else      { b0 = (1 - c) / 2 / a0; b1 =  (1 - c) / a0; }
    b2 = b0; a1 = -2 * c / a0; a2 = (1 - al) / a0;
  }
  float f(float x) { float y = b0 * x + z1; z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y; return y; }
  void clear() { z1 = z2 = 0; }
};

struct IbiDetector {
  // 0.5~4Hz 대역통과 → 봉우리 검출 → 포물선 보간으로 1샘플(10ms)보다 정밀하게
  //  - 봉우리 판정은 절대 높이가 아니라 '직전 골에서 얼마나 솟았나(prominence)'로 → 호흡 기저선 흔들림에 강함
  //  - 300ms 안에 더 큰 봉우리가 오면 교체(불응기) → 상승 구간 잔물결·중복파(dicrotic)에 안 속음
  Biquad hp, lp;
  float dc = 0, x0 = 0, x1 = 0, x2 = 0;
  float wmin = 0, wmax = 0, trough = 0, promAvg = 0;
  uint32_t n = 0;
  double lastPeak = -1;                        // 샘플 단위
  bool cand = false; double cPk = 0; float cVal = 0, cProm = 0;
  int16_t hist[5]; int nh = 0, hi = 0, badRun = 0;

  void begin() { hp.design(true, 0.5f, 100, 0.7071f); lp.design(false, 4.0f, 100, 0.7071f); }
  void reset() { n = 0; lastPeak = -1; cand = false; nh = hi = badRun = 0; promAvg = 0; hp.clear(); lp.clear(); x0 = x1 = x2 = 0; }

  float median() {
    int16_t t[5]; for (int i = 0; i < nh; i++) t[i] = hist[i];
    for (int i = 1; i < nh; i++) { int16_t k = t[i]; int j = i - 1; while (j >= 0 && t[j] > k) { t[j + 1] = t[j]; j--; } t[j + 1] = k; }
    return t[nh / 2];
  }
  int16_t classify(float ibi) {
    int16_t v = (int16_t)lroundf(fminf(ibi, 30000));
    if (ibi < 300 || ibi > 1500) return -v;                 // 40~200bpm 밖
    if (nh >= 3) {
      float med = median();
      if (fabsf(ibi - med) / med > 0.2f) {                   // 최근 IBI 중앙값보다 20% 넘게 튐
        if (++badRun >= 5) { nh = hi = 0; badRun = 0; }      // 계속 튀면 기준 초기화(심박이 실제로 바뀐 경우)
        return -v;
      }
    }
    badRun = 0;
    hist[hi] = v; hi = (hi + 1) % 5; if (nh < 5) nh++;
    return v;
  }
  int16_t push(uint32_t ir) {
    if (ir < fingerMin) { if (n) reset(); return 0; }
    if (n == 0) dc = ir;
    dc += ((float)ir - dc) * 0.01f;
    float y = lp.f(hp.f((float)ir - dc));
    x0 = x1; x1 = x2; x2 = -y;            // 맥박 때 IR이 줄어드므로 뒤집어서 봉우리로
    n++;
    if (n < 100) return 0;                // 필터 안정화
    if (n == 100) { wmin = wmax = x2; trough = x2; }
    if (n < 300) { wmin = fminf(wmin, x2); wmax = fmaxf(wmax, x2); return 0; }
    if (n == 300) promAvg = 0.5f * (wmax - wmin);

    trough = fminf(trough, x1);
    promAvg *= 0.999f;                    // 신호가 약해져도 다시 잡히게 천천히 낮춤
    int16_t out = 0;

    if (x1 > x0 && x1 >= x2) {            // 국소 최대
      float prom = x1 - trough;
      if (prom > 0.5f * promAvg && prom > MIN_PROM) {
        float den = x0 - 2 * x1 + x2;
        float d = (den != 0) ? 0.5f * (x0 - x2) / den : 0;
        double pk = (double)(n - 2) + d;  // x1의 샘플 번호 + 보간 오프셋
        if (!cand) { cand = true; cPk = pk; cVal = x1; cProm = prom; }
        else if (x1 > cVal) { cPk = pk; cVal = x1; cProm = prom; }   // 300ms 안의 더 큰 봉우리로 교체
      }
    }
    // 후보 확정: 후보 후 300ms 동안 더 큰 봉우리가 없으면
    if (cand && ((double)(n - 1) - cPk) * 10.0 >= 300) {
      if (lastPeak >= 0) out = classify((float)((cPk - lastPeak) * 10.0));
      lastPeak = cPk;
      promAvg = (promAvg == 0) ? cProm : 0.9f * promAvg + 0.1f * cProm;
      trough = x2;
      cand = false;
    }
    return out;
  }
} ibiDet;

// ================= 진동 / LED =================
void vibOffCb(void*) { digitalWrite(VIB_PIN, LOW); }
void vibrate(float sec) {
  esp_timer_stop(vibTimer);
  if (sec <= 0) { digitalWrite(VIB_PIN, LOW); return; }
  digitalWrite(VIB_PIN, HIGH);
  esp_timer_start_once(vibTimer, (uint64_t)(sec * 1e6));
}

// ================= BLE =================
class SrvCb : public BLEServerCallbacks {
  void onConnect(BLEServer*) override { bleConnected = true; }
  void onDisconnect(BLEServer* s) override { bleConnected = false; s->startAdvertising(); }
};
class CmdCb : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic* c) override {
    auto v = c->getValue();
    char buf[32] = {0};
    strncpy(buf, v.c_str(), sizeof(buf) - 1);
    xQueueSend(cmdQ, buf, 0);   // 실제 처리는 logger 태스크에서
  }
};
void setupBLE() {
  BLEDevice::init("ASD-Wearable");
  BLEDevice::setMTU(185);       // 패킷 158바이트라 MTU가 커야 한 번에 감
  BLEServer* s = BLEDevice::createServer();
  bleServer = s;
  s->setCallbacks(new SrvCb());
  BLEService* svc = s->createService(SVC_UUID);
  dataChar = svc->createCharacteristic(DATA_UUID, BLECharacteristic::PROPERTY_NOTIFY);
  dataChar->addDescriptor(new BLE2902());
  BLECharacteristic* cmd = svc->createCharacteristic(
      CMD_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR);
  cmd->setCallbacks(new CmdCb());
  svc->start();
  BLEDevice::getAdvertising()->addServiceUUID(SVC_UUID);
  BLEDevice::getAdvertising()->setScanResponse(true);   // 128bit UUID + 이름이 광고 31바이트를 넘어서 이름은 스캔응답으로
  BLEDevice::startAdvertising();
}

// ================= 태스크: 센서 (PPG + 가속도 + IBI) =================
void sensorTask(void*) {
  TickType_t last = xTaskGetTickCount();
  uint32_t fallbackNext = millis();
  int btnPrev = HIGH; uint32_t btnT = 0;
  uint32_t irs[32];

  for (;;) {
    vTaskDelayUntil(&last, pdMS_TO_TICKS(5));

    if (pendingAmp >= 0 && hasPPG) { ppg.setPulseAmplitudeIR((uint8_t)pendingAmp); pendingAmp = -1; }

    int nNew = 0;
    if (hasPPG) {
      ppg.check();
      while (ppg.available() && nNew < 32) { irs[nNew++] = ppg.getFIFOIR(); ppg.nextSample(); }
    } else {  // PPG 없으면 10ms 타이머로 행 생성 (가속도·GSR 테스트용)
      while ((int32_t)(millis() - fallbackNext) >= 0 && nNew < 32) { irs[nNew++] = 0; fallbackNext += 10; }
    }
    if (nNew == 0) continue;

    uint32_t now = millis();
    for (int i = 0; i < nNew; i++) {
      Row r;
      r.t_ms = now - (uint32_t)(nNew - 1 - i) * 10;
      r.ppg = irs[i];
      r.ibi = hasPPG ? ibiDet.push(irs[i]) : 0;

      r.ax = r.ay = r.az = 0;
      if (hasIMU) {
        sensors_event_t a, g, t;
        mpu.getEvent(&a, &g, &t);
        r.ax = a.acceleration.x / 9.80665f;
        r.ay = a.acceleration.y / 9.80665f;
        r.az = a.acceleration.z / 9.80665f;
      }

      portENTER_CRITICAL(&gsrMux);
      if (gsrNew) { r.gsr = gsrLatest; gsrNew = false; } else r.gsr = -1;
      portEXIT_CRITICAL(&gsrMux);

      r.event = 0;
      if (i == nNew - 1) {
        int b = digitalRead(EVENT_BTN);
        if (b == LOW && btnPrev == HIGH && now - btnT > 200) { r.event = 1; btnT = now; }
        btnPrev = b;
        if (pendingEvent) { r.event = pendingEvent; pendingEvent = 0; }
      }

      if (xQueueSend(rowQ, &r, 0) != pdTRUE) dropCount++;
    }
  }
}

// ================= 태스크: GSR (하드웨어 타이머 32Hz) =================
void gsrTimerCb(void*) { xTaskNotifyGive(gsrTaskH); }
void gsrTask(void*) {
  int64_t prev = 0;
  for (;;) {
    ulTaskNotifyTake(pdTRUE, portMAX_DELAY);
    int64_t t = esp_timer_get_time();
    if (prev) { int64_t dt = t - prev; if (dt < gsrDtMin) gsrDtMin = dt; if (dt > gsrDtMax) gsrDtMax = dt; }
    prev = t;
    uint32_t s = 0;
    for (int i = 0; i < 16; i++) s += analogRead(GSR_PIN);   // 16번 평균
    portENTER_CRITICAL(&gsrMux);
    gsrLatest = s / 16; gsrNew = true;
    portEXIT_CRITICAL(&gsrMux);
  }
}

// ================= 명령 처리 =================
void handleCmd(const char* c) {
  while (*c == ' ') c++;
  switch (toupper(c[0])) {
    case 'V': vibrate(atof(c + 1)); Serial.printf("# ok vib %.1fs\n", atof(c + 1)); break;
    case 'L': digitalWrite(LED_PIN, c[1] == '1' ? HIGH : LOW); Serial.printf("# ok led %c\n", c[1]); break;
    case 'E': pendingEvent = (uint8_t)constrain(atoi(c + 1), 1, 255); Serial.printf("# ok event %d\n", pendingEvent); break;
    case 'P': pendingAmp = constrain((int)strtol(c + 1, nullptr, 0), 0, 255); Serial.printf("# ok ir_amp %d\n", pendingAmp); break;
    case 'F': fingerMin = (uint32_t)atol(c + 1); Serial.printf("# ok finger_min %lu\n", (unsigned long)fingerMin); break;
    case 'C': csvOn = (c[1] == '1'); Serial.printf("# ok csv %d\n", csvOn); break;
    case 'S': break;  // 통계는 logger가 출력
    default: Serial.printf("# unknown cmd: %s\n", c);
  }
}

// ================= 태스크: 출력 (CSV / SD / BLE / 통계) =================
static inline void put16(uint8_t* p, uint16_t v) { memcpy(p, &v, 2); }
static inline void put32(uint8_t* p, uint32_t v) { memcpy(p, &v, 4); }

void loggerTask(void*) {
  char line[128];
  char sbuf[32]; int sl = 0;
  char cmd[32];
  Row r;
  const int ROWS_PER_PKT = 10, HDR = 8, ROWB = 15;
  uint8_t pkt[HDR + ROWB * ROWS_PER_PKT];
  int pr = 0; uint16_t seq = 0;
  uint32_t nRows = 0, nGsr = 0, nIbi = 0, nBad = 0, statT = millis();
  uint32_t prevT = 0, gapCnt = 0, gapMax = 0;   // 행 사이 시간 끊김 진단
  bool statNow = false;
#if USE_SD
  File& f = logFile; uint32_t flushT = millis();
#endif

  for (;;) {
    if (xQueueReceive(rowQ, &r, pdMS_TO_TICKS(20)) == pdTRUE) {
      // --- CSV: t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event ---
      int n = snprintf(line, sizeof(line), "%lu,%lu,", (unsigned long)r.t_ms, (unsigned long)r.ppg);
      if (r.ibi) n += snprintf(line + n, sizeof(line) - n, "%d", r.ibi);
      line[n++] = ',';
      if (r.gsr >= 0) n += snprintf(line + n, sizeof(line) - n, "%ld", (long)r.gsr);
      n += snprintf(line + n, sizeof(line) - n, ",%.3f,%.3f,%.3f,,", r.ax, r.ay, r.az);
      if (r.event) n += snprintf(line + n, sizeof(line) - n, "%u", r.event);
      line[n++] = '\n';
      if (csvOn) Serial.write((const uint8_t*)line, n);
#if USE_SD
      if (f) { f.write((const uint8_t*)line, n); if (millis() - flushT > 1000) { f.flush(); flushT = millis(); } }
#endif
      if (prevT && r.t_ms - prevT > 50) {          // 50ms 넘게 행이 없었으면 끊김
        uint32_t g = r.t_ms - prevT; gapCnt++; if (g > gapMax) gapMax = g;
        Serial.printf("# gap %lums at t=%lu\n", (unsigned long)g, (unsigned long)prevT);
      }
      prevT = r.t_ms;
      nRows++; if (r.gsr >= 0) nGsr++; if (r.ibi > 0) nIbi++; else if (r.ibi < 0) nBad++;

      // --- BLE 패킷: 10행(100ms)마다 notify ---
      if (pr == 0) { pkt[0] = 1; pkt[1] = ROWS_PER_PKT; put16(pkt + 2, seq); put32(pkt + 4, r.t_ms); }
      uint8_t* p = pkt + HDR + pr * ROWB;
      put32(p, r.ppg);
      put16(p + 4,  (uint16_t)(int16_t)lroundf(constrain(r.ax, -16.f, 16.f) * 1000));
      put16(p + 6,  (uint16_t)(int16_t)lroundf(constrain(r.ay, -16.f, 16.f) * 1000));
      put16(p + 8,  (uint16_t)(int16_t)lroundf(constrain(r.az, -16.f, 16.f) * 1000));
      put16(p + 10, r.gsr >= 0 ? (uint16_t)r.gsr : 0xFFFF);
      put16(p + 12, (uint16_t)r.ibi);
      p[14] = r.event;
      if (++pr == ROWS_PER_PKT) {
        if (bleConnected) {
          // MTU가 161 이상이면 158바이트 한 번에, 작으면 (MTU-3)씩 순서대로 나눠 보냄
          // → 앱(FirmwarePacketDecoder)이 헤더 기준으로 다시 이어 붙임
          uint16_t mtu = bleServer->getPeerMTU(bleServer->getConnId());
          if (mtu < 23) mtu = 23;
          size_t chunk = mtu - 3;
          for (size_t off = 0; off < sizeof(pkt); off += chunk) {
            size_t len = sizeof(pkt) - off < chunk ? sizeof(pkt) - off : chunk;
            dataChar->setValue(pkt + off, len);
            dataChar->notify();
          }
        }
        pr = 0; seq++;
      }
    }

    // --- 명령 (시리얼 줄 / BLE) ---
    while (Serial.available()) {
      char ch = Serial.read();
      if (ch == '\n' || ch == '\r') {
        if (sl) { sbuf[sl] = 0; if (toupper(sbuf[0]) == 'S') statNow = true; handleCmd(sbuf); sl = 0; }
      } else if (sl < 31) sbuf[sl++] = ch;
    }
    while (xQueueReceive(cmdQ, cmd, 0) == pdTRUE) { if (toupper(cmd[0]) == 'S') statNow = true; handleCmd(cmd); }

    // --- 60초마다 검증 통계 (목표: ppg≈6000, gsr≈1920) ---
    if (statNow || millis() - statT >= 60000) {
      float sec = (millis() - statT) / 1000.0f;
      Serial.printf("# %.1fs: rows(ppg)=%lu gsr=%lu ibi_ok=%lu ibi_noise=%lu drop=%lu gaps=%lu(max %lums) gsr_dt=%lld~%lldus ble=%d\n",
                    sec, (unsigned long)nRows, (unsigned long)nGsr, (unsigned long)nIbi, (unsigned long)nBad,
                    (unsigned long)dropCount, (unsigned long)gapCnt, (unsigned long)gapMax,
                    gsrDtMin == INT64_MAX ? 0LL : (long long)gsrDtMin,
                    (long long)gsrDtMax, bleConnected);
      nRows = nGsr = nIbi = nBad = 0; dropCount = 0; gapCnt = gapMax = 0;
      gsrDtMin = INT64_MAX; gsrDtMax = 0;
      statT = millis(); statNow = false;
    }
  }
}

// ================= setup =================
int scanI2C() {
  int n = 0;
  for (byte a = 1; a < 127; a++) {
    Wire.beginTransmission(a);
    if (Wire.endTransmission() == 0) { Serial.printf("# i2c 0x%02X\n", a); n++; }
  }
  return n;
}

void setup() {
  Serial.begin(SERIAL_BAUD);
  delay(500);
  Serial.println("# ASD wearable fw v0.3");

  pinMode(VIB_PIN, OUTPUT); digitalWrite(VIB_PIN, LOW);
  pinMode(LED_PIN, OUTPUT); digitalWrite(LED_PIN, LOW);
  pinMode(EVENT_BTN, INPUT_PULLUP);

  Wire.begin(SDA_PIN, SCL_PIN);
  if (scanI2C() == 0) {
    Wire.end(); Wire.begin(SDA_PIN, 23);
    Serial.println("# SCL 22 no device -> retry 23");
    if (scanI2C() == 0) Serial.println("# !! no I2C device");
  }
  Wire.setClock(400000);

  hasPPG = ppg.begin(Wire, I2C_SPEED_FAST);
  if (hasPPG) {
    // (LED 전류, 4개 평균, 모드 2=Red+IR, 400Hz → 평균 후 100Hz, 펄스폭 411us, ADC 4096)
    // v0.3: ADC 범위 16384→4096 (같은 빛에 숫자 4배 → 맥박 진폭이 잘 보임), 4개 평균으로 잡음 절반
    ppg.setup(ledAmpIR, 4, 2, 400, 411, 4096);
    ppg.clearFIFO();
    ibiDet.begin();
  }
  hasIMU = mpu.begin(0x68, &Wire) || mpu.begin(0x69, &Wire);
  if (hasIMU) { mpu.setAccelerometerRange(MPU6050_RANGE_8_G); mpu.setFilterBandwidth(MPU6050_BAND_44_HZ); }
  Serial.printf("# MAX30102=%d MPU6050=%d\n", hasPPG, hasIMU);

  analogReadResolution(12);
  analogSetPinAttenuation(GSR_PIN, ADC_11db);

#if USE_SD
  if (SD.begin(SD_CS)) {
    char name[24];
    for (int i = 0; i < 1000; i++) { snprintf(name, sizeof(name), "/log%03d.csv", i); if (!SD.exists(name)) break; }
    logFile = SD.open(name, FILE_WRITE);
    if (logFile) { logFile.println("t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event"); Serial.printf("# SD %s\n", name); }
  } else Serial.println("# !! SD init fail");
#endif

  rowQ = xQueueCreate(256, sizeof(Row));
  cmdQ = xQueueCreate(8, 32);

  esp_timer_create_args_t va = {}; va.callback = &vibOffCb; va.name = "vib";
  esp_timer_create(&va, &vibTimer);

  setupBLE();
  Serial.println("t_ms,ppg_ir,ibi_ms,gsr_raw,ax,ay,az,lux,event");

  xTaskCreatePinnedToCore(gsrTask,    "gsr",    3072, nullptr, 6, &gsrTaskH, 1);
  xTaskCreatePinnedToCore(sensorTask, "sensor", 4096, nullptr, 5, nullptr,   1);
  xTaskCreatePinnedToCore(loggerTask, "logger", 6144, nullptr, 2, nullptr,   0);

  esp_timer_create_args_t ga = {}; ga.callback = &gsrTimerCb; ga.name = "gsr";
  esp_timer_handle_t gt; esp_timer_create(&ga, &gt);
  esp_timer_start_periodic(gt, 31250);   // 32 Hz
}

void loop() { vTaskDelete(nullptr); }
