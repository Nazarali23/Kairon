#pragma once
// Ayarlar, pinler, paylasilan global durum ve ileri bildirimler
#include "driver/gpio.h"
#include "driver/rtc_io.h"
#include "esp_heap_caps.h"
#include "esp_sleep.h"
#include "secrets.h" // WIFI_SSID, WIFI_PASS, GROQ_KEY, GEMINI_KEY, SUPABASE_URL, SUPABASE_KEY
#include <Adafruit_GFX.h>
#include <Adafruit_ST7789.h>
#include <Arduino.h>
#include <ArduinoJson.h>
#include <ESP_I2S.h>
#include <ESPmDNS.h>
#include <HTTPClient.h>
#include <LittleFS.h>
#include <SPI.h>
#include <WebServer.h>
#include <WiFi.h>
#include <WiFiClientSecure.h>
#include <WiFiUdp.h>
#include <time.h>

#ifndef GEMINI_KEY
#define GEMINI_KEY                                                             \
  "" // bos ise vektor (embedding) ozelligi kapali, kelime aramasi calisir
#endif
#ifndef SUPABASE_URL
#define SUPABASE_URL ""
#endif
#ifndef SUPABASE_KEY
#define SUPABASE_KEY ""
#endif

// ---- Modul anahtarlari ----
#define USE_TFT 1
#define USE_MIC 1
#define USE_PIR 1
#define USE_SERVOS 1
#define USE_SONAR                                                              \
  1 // 2x HC-SR04 (sol 42/41, sag 40/39). Seri monitorden /sonar on|off ile de
    // acilip kapatilir
#define ENABLE_SLEEP                                                           \
  1 // 1: Uzun sure (12 dk) ses/hareket yoksa tamamen derin uykuya gec ve PIR
    // ile uyan. Saat ekrani ise 45 sn bosta kalinca acilir.
#define PLAYBACK_TEST 0 // 1: kaydi sadece geri cal (yapay zekayi atla)
#define DEBUG_LEVEL 0
#define TFT_INVERT                                                             \
  false // ekran renkleri ters ise (siyah/beyaz yer degistirmis) true<->false
        // degistir
#define TFT_MIRROR_X                                                           \
  1 // 1: ST7789 yatay ayna duzeltmesi (yazilar ayna gibi ters ise 1 yap)
#define TFT_SPI_FREQ                                                           \
  12000000 // 12MHz: jumper kablo parazitini ve beyaz ekran bit kaymalarini
           // onler
#define WIFI_TX_POWER                                                          \
  WIFI_POWER_17dBm // Dengeli TX gucu (19.5dBm tepe akim dusumunu ve ekran
                   // kararmasini azaltir)

// ---- Yapay zeka ----
#define STT_MODEL "whisper-large-v3-turbo"
String llmModel = "qwen/qwen3.8-27b";

// Groq ucretsiz katmanda bu modelin dakikalik cikis token siniri ~1000.
// max_tokens bunun altinda tutulur.
#define LLM_MAXTOK_CHAT 300
#define LLM_MAXTOK_SPONT 300
#define LLM_MAXTOK_CONSOL 500

const char *SYSTEM_PROMPT_BASE =
    "Sen masa ustunde duran akilli robot asistan Kairon'sun. "
    "Bilgisayara bagli bir Kairon PC Ajanin var. Kullanici bilgisayarda, "
    "masaustunde veya dosyalarda bir islem istediginde 'yapamam' veya "
    "'erisimim yok' deme! "
    "Gorevi bilgisayara devretmek icin cevabina mutlaka [[PC: yapilacak "
    "gorev]] etiketini ekle ve kullaniciya islemi bilgisayara ilettigini "
    "soyle. "
    "Turkce konus. Emoji, markdown, madde isareti ve ozel karakter kullanma. "
    "Kullanicinin adini biliyorsan yerinde ve dogal sekilde kullan.";

// ---- Pinler ----
#define TFT_DC 9
#define TFT_CS 10
#define TFT_MOSI 11
#define TFT_CLK 12
#define TFT_RST 13
#define I2S_DOUT 7
#define I2S_BCLK 15
#define I2S_LRC 16
#define MIC_SCK 4
#define MIC_WS 5
#define MIC_SD 6
#define PIR_PIN 2

// ---- Servo Motor Pinleri ve Kalibrasyon ----
#define SERVO_PAN_PIN                                                          \
  18 // Sag-Sol (Yatay) MG90S Servo -> Pin 18 (0: Tam Sag, 100: Merkez, 180: Tam
     // Sol)
#define SERVO_TILT_PIN                                                         \
  17 // Yukari-Asagi (Dikey) MG90S Servo -> Pin 17 (60: Tam Asagi, 90: Merkez,
     // 160: Tam Yukari)

#define PAN_CENTER 100.0f
#define PAN_MIN 0.0f
#define PAN_MAX 180.0f

#define TILT_CENTER 90.0f
#define TILT_MIN 60.0f          // Tam Asagi alt sinir
#define TILT_MAX 160.0f         // Tam Yukari ust sinir
#define TILT_MECH_OFFSET -10.0f // Mekanik kalibrasyon ofseti
#define TILT_DIR_MULT 1.0f      // Yon ters ise -1.0f yapilabilir

// Hicbir hareket bu hizi (derece/sn) gecemez: kablolari, disli dislerini ve 5V
// beslemeyi korur. Ani tepkiler bile yumusak S-egrisiyle sinir icinde kalir.
#define SERVO_ABS_MAX_SPEED 90.0f

// ---- 2x HC-SR04 Ultrasonik Sensor Pinleri ----
#define SONAR_L_TRIG 42 // sol sensor Trig
#define SONAR_L_ECHO                                                           \
  41 // sol sensor Echo  (5V cikis! bolucu kullan, bkz. Sonar.h)
#define SONAR_R_TRIG 40 // sag sensor Trig
#define SONAR_R_ECHO 39 // sag sensor Echo  (5V cikis! bolucu kullan)

// ---- IoT, Donanim Anahtarlari ve Mod Degiskenleri ----
bool powerOn = true;
int activeMode = 0; // 0: Normal, 1: Calisma, 2: Uyku, 3: Disarida
String activeModesStr =
    "normal"; // Coklu mod: "normal,office", "office,focus", vb.

// Runtime donanim kapatma anahtarlari (mobilden anlik kontrol)
volatile bool micEnabled = true;
volatile bool speakerEnabled = true;
volatile bool servoEnabled = true;

// Ekran parlakligi (0..100) ve Pomodoro / Bakim ayarlari
volatile int screenBrightness = 100;
volatile int pomoWorkMin = 25;
volatile int pomoBreakMin = 5;
volatile int careIntervalMin = 30;
volatile int careWaterMin = 30;
volatile int careStretchMin = 45;
volatile uint32_t careWaterRemSec = 30 * 60;
volatile uint32_t careStretchRemSec = 45 * 60;
volatile uint8_t careAlertType = 0; // 0: yok, 1: su icme (su damlasi), 2: esneme molasi
volatile uint8_t careTestReq = 0;   // 0: yok, 1: su testi, 2: esneme testi
volatile int pomoCmdPending =
    0; // 0: yok, 1: start, 2: pause, 3: resume, 4: break, 5: reset
volatile bool sonarRecalibrateReq = false;
volatile bool followupsSyncRequested = false;
volatile bool autoWakePc = false;
volatile bool pcOnlineFlag = false;
unsigned long lastPcSeenMs = 0;

// Sunum Modu & Temassiz El Hareketi (Air-Gesture Controller) durumlari
volatile bool presentationMode = false;
volatile uint8_t presentationHoldAction =
    0; // 0: Sunumu durdur (ESC), 1: Siyah ekran (B), 2: PC kilitle
volatile bool gestureSwapDir = false;
volatile uint8_t sleepAlarmRepeatMin =
    5; // Uyku modunda alarm tekrar suresi (5..10 dk)
volatile int gestureLastType =
    0; // 0: yok, 1: sonraki slayt, 2: onceki slayt, 3: 1sn basili (hold)
volatile int gestureLastDeltaMs = 0;
volatile unsigned long gestureLastEventMs = 0;
volatile uint32_t gestureSeq = 0;
volatile int pendingGestureCode =
    0; // Core 1 -> Core 0: 1=next, 2=prev, 3=stop, 4=black, 5=lock
volatile int pendingGestureDtMs = 0;
volatile bool activeAlarmOpen =
    false; // Aktif (kapatilmamis) hatirlatici/alarm var mi
volatile bool robotAsleepNow =
    false; // Uyku gozleri, saat ekrani veya gece uyku modunda mi
SemaphoreHandle_t rtEvtMutex = nullptr;
volatile bool rtNeedAiReply = false;
volatile bool rtNeedHelloNow = false;
volatile bool rtNeedRemindersChanged = false;
String rtGuardPayload = "";
String rtAlarmPayload = "";
String rtGesturePayload = "";
struct RtQueuedEvent {
  String evt;
  String payload;
};
static constexpr int RT_EVENT_Q_CAP = 6;
RtQueuedEvent rtEventQ[RT_EVENT_Q_CAP];
int rtEventQCount = 0;
inline void queueSafeRtBroadcast(uint8_t kind, const String &payload);
inline void queueSafeRtEvent(const String &evt, const String &payload);
inline void queueSafeRtHelloNow();

inline bool isModeActive(const char *m) {
  if (!m || !m[0])
    return false;
  return activeModesStr.indexOf(m) >= 0;
}

inline bool isPresentationActive() {
  return (bool)presentationMode && isModeActive("focus");
}

inline bool isFocusWorkActive() {
  return isModeActive("focus") && !presentationMode;
}

inline int encodeActiveModesToInt() {
  int val = 64;
  if (isModeActive("normal"))
    val |= 1;
  if (isModeActive("focus"))
    val |= 2;
  if (isModeActive("sleep"))
    val |= 4;
  if (isModeActive("guard"))
    val |= 8;
  if (isModeActive("care"))
    val |= 16;
  if (isModeActive("office"))
    val |= 32;
  if (!micEnabled)
    val |= 256;
  if (!speakerEnabled)
    val |= 512;
  if (!servoEnabled)
    val |= 1024;
  int pw = constrain((int)pomoWorkMin, 1, 60);
  int pb = constrain((int)pomoBreakMin, 1, 30);
  val |= ((pw & 0x3F) << 11);
  val |= ((pb & 0x1F) << 17);
  if (autoWakePc)
    val |= (1 << 22);
  if (presentationMode)
    val |= (1 << 23);
  val |= (((int)presentationHoldAction & 0x03) << 24);
  if (gestureSwapDir)
    val |= (1 << 26);
  val |= ((constrain((int)sleepAlarmRepeatMin, 5, 10) & 0x0F) << 27);
  return val;
}

inline void updateActiveModesFromInt(int val) {
  activeModesStr = "";
  if (val >= 64) {
    // Coklu Mod Bitmask: 64: bayrak, 1: normal, 2: focus, 4: sleep, 8: guard,
    // 16: care, 32: office
    if (val & 1)
      activeModesStr += "normal,";
    if (val & 2)
      activeModesStr += "focus,";
    if (val & 4)
      activeModesStr += "sleep,";
    if (val & 8)
      activeModesStr += "guard,";
    if (val & 16)
      activeModesStr += "care,";
    if (val & 32)
      activeModesStr += "office,";
    // Donanim anahtarlari (0 = acik, 1 = kapali -> eski 96 degeri tumunu acik
    // tutar)
    micEnabled = ((val & 256) == 0);
    speakerEnabled = ((val & 512) == 0);
    servoEnabled = ((val & 1024) == 0);
    int pw = (val >> 11) & 0x3F;
    if (pw >= 1 && pw <= 60)
      pomoWorkMin = pw;
    int pb = (val >> 17) & 0x1F;
    if (pb >= 1 && pb <= 30)
      pomoBreakMin = pb;
    autoWakePc = ((val & (1 << 22)) != 0);
    presentationMode = ((val & (1 << 23)) != 0);
    presentationHoldAction = (uint8_t)((val >> 24) & 0x03);
    gestureSwapDir = ((val & (1 << 26)) != 0);
    int sar = (val >> 27) & 0x0F;
    if (sar >= 5 && sar <= 10)
      sleepAlarmRepeatMin = (uint8_t)sar;
    if (activeModesStr.endsWith(","))
      activeModesStr.remove(activeModesStr.length() - 1);
    if (!activeModesStr.length())
      activeModesStr = "normal";
  } else {
    // Tekil Mod / Legacy
    switch (val) {
    case 1:
      activeModesStr = "focus,";
      break;
    case 2:
      activeModesStr = "sleep,";
      break;
    case 3:
      activeModesStr = "guard,";
      break;
    case 4:
      activeModesStr = "care,";
      break;
    case 5:
      activeModesStr = "office,";
      break;
    default:
      activeModesStr = "normal,";
      break;
    }
  }
  if (activeModesStr.endsWith(",")) {
    activeModesStr.remove(activeModesStr.length() - 1);
  }
  if (activeModesStr.length() == 0)
    activeModesStr = "normal";

  // legacy activeMode degiskenini de uyumlu tut
  if (isModeActive("sleep"))
    activeMode = 2;
  else if (isModeActive("focus"))
    activeMode = 1;
  else if (isModeActive("guard"))
    activeMode = 3;
  else
    activeMode = 0;

  Serial.printf(
      "[MOD] Aktif modlar: %s | mic=%d spk=%d srv=%d | pomo=%d/%d dk\n",
      activeModesStr.c_str(), (int)micEnabled, (int)speakerEnabled,
      (int)servoEnabled, (int)pomoWorkMin, (int)pomoBreakMin);
}
int faceStyle = 0;
String robotOwnerId = ""; // Supabase owner_id (Kullanici UUID)
String pcOwnerId = "";    // PC Ajaninin bagli oldugu Kullanici UUID
volatile bool robotPairedFlag =
    false;                   // Core0/Core1 arasi atomik eslestirme bayragi
String robotPairingPin = ""; // 6 haneli QR / Eslestirme PIN'i
String pcLocalHost =
    ""; // PC ajaninin LAN IP:port adresi (ornek 192.168.1.25:8765)
String pcMacAddress =
    ""; // Wake-on-LAN icin PC MAC adresi (ornek D0:39:57:1B:37:D7)
volatile uint8_t pcNetMode = 0; // 0: OTO (Alt-ag), 1: LAN (Ayni ag), 2: BULUT/RT (Farkli ag)
volatile unsigned long pcLanCooldownUntilMs = 0;
String lastReportedLocalIp = "";
TaskHandle_t cloudTask = nullptr;
TaskHandle_t faceHandle = nullptr;
TaskHandle_t servoHandle = nullptr;
SemaphoreHandle_t tftMutex =
    nullptr;                     // SPI / ST7789 coklu gorev kilit mekanizmasi
SemaphoreHandle_t fuMutex = nullptr; // Core0/Core1 alarm/takip dizi koruma mutexi
volatile bool tftPaused = false; // Uyku sirasinda faceTask'i guvenle duraklatir
char appSayBuf[320];             // PC ajani / /say dogrudan seslendirme
volatile bool appSayReady = false;
char appAskBuf[320]; // Mobilden gelen YZ soru/komut (askAndSpeak)
volatile bool appAskReady = false;
String lastAiQuestion = "";
String lastAiReply = "";
volatile uint32_t aiReplySeq = 0;

// Coklu kanal (LAN + Realtime + DB) cift calisma onleyici op_id tamponu
inline bool markOpIdHandled(const String &opId) {
  if (!opId.length())
    return true;
  static String seenOps[16];
  static int seenPos = 0;
  for (int i = 0; i < 16; i++) {
    if (seenOps[i] == opId)
      return false; // zaten islendi
  }
  seenOps[seenPos] = opId;
  seenPos = (seenPos + 1) % 16;
  return true;
}

// Kapatilan alarmlarin yaris kosulu ile 45sn icinde yeniden yuklenmesini onler
inline bool _alarmDismissLookup(int alarmId, bool write) {
  if (alarmId <= 0) return false;
  static int dIds[8] = {0};
  static unsigned long dMs[8] = {0};
  static int dPos = 0;
  unsigned long now = millis();
  if (write) {
    for (int i = 0; i < 8; i++) {
      if (dIds[i] == alarmId) { dMs[i] = now; return true; }
    }
    dIds[dPos] = alarmId;
    dMs[dPos] = now;
    dPos = (dPos + 1) % 8;
    return true;
  }
  for (int i = 0; i < 8; i++) {
    if (dIds[i] == alarmId && (now - dMs[i] < 45000UL)) return true;
  }
  return false;
}

inline void markAlarmDismissedLocal(int alarmId) {
  _alarmDismissLookup(alarmId, true);
}

inline bool isAlarmDismissedRecently(int alarmId) {
  return _alarmDismissLookup(alarmId, false);
}

// Ileri bildirim (Forward declaration)
String runConsoleCommand(String s);
String cloudSendPcCommand(const String &utterance);
String sendWakeOnLan(const String &targetMac = "");
bool isSameSubnetHost(const String &hostPort);
bool refreshPcStateFromCloud(bool probeLan = false);
String calibratePcNetwork(const String &arg = "");
void saveHwConfigLocal();
void loadHwConfigLocal();
void realtimeBroadcastEvent(const String &eventName, const String &jsonPayload);
void realtimePauseForVoice();
void realtimeResumeAfterVoice();
void notifyModesChanged();

inline void queueSafeRtBroadcast(uint8_t kind, const String &payload) {
  if (!rtEvtMutex)
    rtEvtMutex = xSemaphoreCreateMutex();
  if (rtEvtMutex && xSemaphoreTake(rtEvtMutex, pdMS_TO_TICKS(50)) == pdTRUE) {
    if (kind == 1)
      rtNeedAiReply = true;
    else if (kind == 2)
      rtGuardPayload = payload;
    else if (kind == 3)
      rtAlarmPayload = payload;
    else if (kind == 4)
      rtGesturePayload = payload;
    xSemaphoreGive(rtEvtMutex);
  }
  if (cloudTask)
    xTaskNotifyGive(cloudTask);
}

inline void queueSafeRtEvent(const String &evt, const String &payload) {
  if (!rtEvtMutex)
    rtEvtMutex = xSemaphoreCreateMutex();
  if (rtEvtMutex && xSemaphoreTake(rtEvtMutex, pdMS_TO_TICKS(30)) == pdTRUE) {
    if (rtEventQCount < RT_EVENT_Q_CAP) {
      rtEventQ[rtEventQCount].evt = evt;
      rtEventQ[rtEventQCount].payload = payload;
      rtEventQCount++;
    } else {
      for (int i = 1; i < RT_EVENT_Q_CAP; i++) {
        rtEventQ[i - 1] = rtEventQ[i];
      }
      rtEventQ[RT_EVENT_Q_CAP - 1].evt = evt;
      rtEventQ[RT_EVENT_Q_CAP - 1].payload = payload;
    }
    xSemaphoreGive(rtEvtMutex);
  }
  if (cloudTask)
    xTaskNotifyGive(cloudTask);
}

inline void queueSafeRtHelloNow() {
  rtNeedHelloNow = true;
  if (cloudTask)
    xTaskNotifyGive(cloudTask);
}
const unsigned long SLEEP_AFTER_MS = 5UL * 60UL * 1000UL;
const int SR = 16000;
const int CHUNK = 256;
const int MAX_SEC = 8;
const int MAX_SAMPLES = SR * MAX_SEC;
const int PRE = 10;
const int SILENCE_CHUNKS = 32;    // 01b1e47 calisan deger (~512ms sessizlik)
const float THRESH_MULT = 3.8f;   // 01b1e47 calisan gurultu carpani
const float THRESH_ADD = 90.0f;   // 01b1e47 calisan taban ofseti
const int MIN_VOICED_CHUNKS = 16; // 01b1e47 calisan min ses parcasi (~256ms)

// ---- Ses cikisi / robot sesi ----
const int OUT_RATE = 24000;
const size_t TTS_MAX = (size_t)OUT_RATE * 14;
const size_t MP3_MAX = 200 * 1024;
float ttsSpeed = 1.35f;
float ttsPitch = 0.92f;
float robotMix = 0.45f;
float robotFreq = 90.0f;
float volume = 0.6f;

const uint16_t C_BLACK = 0x0000, C_CYAN = 0x07FF, C_GREEN = 0x07E0,
               C_YELLOW = 0xFFE0, C_WHITE = 0xFFFF;

I2SClass spk;
WiFiClientSecure secure;     // Google TTS
WiFiClientSecure secureGroq; // Groq
WiFiClientSecure secureGem;  // Gemini embedding

enum State { IDLE, LISTENING, THINKING, SPEAKING };
volatile State state = IDLE;

unsigned long tMouth = 0, lastActivity = 0, tSpeakStart = 0, tPipeStart = 0;

int32_t raw[CHUNK];
int16_t pcm[CHUNK];
int16_t pre[PRE][CHUNK];
int preIdx = 0, preCount = 0, voicedChunks = 0;
int16_t *recBuf = nullptr;
size_t recLen = 0;
int silentChunks = 0, loudCount = 0, flushChunks = 0;
float noiseFloor = 50, threshold = 400;
float hpIn = 0, hpOut = 0;

uint8_t *mp3Buf = nullptr;
int16_t *pcmA = nullptr, *pcmB = nullptr, *outBuf = nullptr;
size_t outLen = 0, outPos = 0;
bool playing = false;
volatile int32_t mouthLevel = 0;

unsigned long stateSinceMs = 0; // durum ne zaman degisti (takilma bekcisi icin)
int micFailCount = 0;
unsigned long lastPresenceMs =
    0; // PIR / sonar / konusma ile guncellenir (yuz motoru da okur)

// ---- Dikkat / uyku ayarlari ----
#define CONV_TRACK_MS                                                          \
  90000UL // konusmadan sonra kullaniciya bakmaya devam etme suresi
#define ATTENTION_MS                                                           \
  8000UL // kullanici hareket edince robotun ona donuk kalma suresi (bosta iken)
#define IDLE_SLEEP_AFTER_MS                                                    \
  45000UL // bosta 45 sn cevap verilmezse uyku gozlerine gec (saat oncesi)
#define CLOCK_AFTER_SLEEP_MS                                                   \
  5000UL // uyku gozlerinden 5 sn sonra saat ekrani acilsin
#define DEEP_SLEEP_AFTER_MS                                                    \
  (12UL * 60UL * 1000UL) // 12 dakika boyunca ses ve PIR hareketi yoksa tamamen
                         // derin uykuya gecip kapan

// ---- Moduller arasi paylasilan zaman damgalari ----
volatile unsigned long lastSoundMs =
    0; // mikrofon son ne zaman ses duydu (uykudan uyandirir)
volatile unsigned long lastConvMs =
    0; // son konusma/ses etkinligi (arka plan ag trafigini bekletir)
volatile unsigned long attentionUntilMs = 0; // sonar harekete tepki penceresi
unsigned long sonarConvUntilMs =
    0; // bu zamana kadar sonar aktif; gecince kapat (0=zaten kapali)
extern unsigned long lastTurnMs; // Memory.h'ta tanimli

// ---- Ileriye donuk bildirimler ----
String llmSend(JsonDocument &req);
void setLlmParams(JsonDocument &req, int maxTokens, float temp);
bool embedText(const char *text, bool isQuery, int8_t *out);
bool embedBatch(const int *idxs, int n);
int splitStr(const String &s, char sep, String *parts, int maxN);
void foldTo(const char *s, char *out, size_t cap);
bool cloudEnabled();
void cloudUpsertRec(int idx);
void cloudDeleteRec(uint32_t id);
void cloudSyncDays();
void cloudSyncFollowups();
void cloudPushFollowup(int slot, int id, const String &text, const String &due,
                       const String &recurring);
void enqueueInboxAlert(const char *kind, const String &title,
                       const String &body);
void cloudDeleteDay(int id);
void cloudDeleteFollowup(int id);
void cloudMarkFollowupAsked(int id, const String &recurring,
                            const String &oldDue);
void checkDueAlarms();
void cloudWipeAll();
void cloudPushState();
void cloudPullAll();
void cloudForceAll();
String cloudRecall(const int8_t *queryEmb);
String cloudSendPcCommand(const String &utterance);
void notePresence();
void clearTempAudioBuffers();
void goToSleep();

// ---- Mod ve Ekran Paylasimli Durum Degiskenleri (Modes.h <->
// Display.h/Face.h) ----
enum PomoPhase { POMO_IDLE = 0, POMO_WORK = 1, POMO_BREAK = 2 };
volatile int pomoPhase = POMO_IDLE;
volatile bool pomoPaused = false;
volatile bool pomoAutoPaused = false;
volatile uint32_t pomoRemSec = 25 * 60;
volatile unsigned long pendingGestureSetMs = 0;
volatile uint8_t pcSensorSide =
    0; // 0: otomatik belirleniyor, 1: SOL PC, 2: SAG PC
volatile bool postureBad = false;
volatile float humanDistCm = 999.0f;
volatile float pcDistCm = 999.0f;

volatile bool alarmAlertPending = false;
volatile unsigned long alarmAlertUntilMs = 0;
String alarmAlertText = "";
String alarmAlertTime = "";
volatile bool breakDoneAlertOpen = false;
volatile unsigned long gestureCooldownUntilMs = 0;

unsigned long ms_since(unsigned long t) {
  unsigned long n = millis();
  return n >= t ? n - t : 0;
}

void logHeap(const char *tag) {
  Serial.printf("[HEAP] %s: ic bellek bos %u, en dusuk %u, en buyuk blok %u | "
                "PSRAM bos %u\n",
                tag, (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
                (unsigned)heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL),
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
  if (WiFi.status() == WL_CONNECTED)
    Serial.printf("[WIFI] sinyal %d dBm\n", (int)WiFi.RSSI());
}

const char *stateName(int s) {
  switch (s) {
  case IDLE:
    return "IDLE";
  case LISTENING:
    return "LISTENING";
  case THINKING:
    return "THINKING";
  default:
    return "SPEAKING";
  }
}
