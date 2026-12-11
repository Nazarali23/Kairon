#include "Config.h"
#include "NetGuard.h"
#include "Sonar.h"
#include "CoreMonitor.h"
#include "Servo.h"
#include "Utils.h"
#include "Display.h"
#include "Face.h"
#include "WifiManager.h" // <--- Yorum işaretleri kaldırıldı, tekrar aktif.
#include "Audio.h"
#include "Memory.h"
#include "Brain.h"
#include "Realtime.h"
#include "Cloud.h"
#include "Modes.h"
#include "LocalApi.h"
#include "Conversation.h"
#include "Mic.h"
#include "Console.h"

SET_LOOP_TASK_STACK_SIZE(32 * 1024);   // MP3 cozucu buyuk yigin ister

void setup() {
#if USE_TFT
  // Derin uykudan uyanildiysa kilitlenen pinleri serbest birak
  gpio_deep_sleep_hold_dis();
  gpio_hold_dis((gpio_num_t)TFT_CS);
  gpio_hold_dis((gpio_num_t)TFT_RST);
  tftMutex = xSemaphoreCreateMutex();
#endif
  Serial.begin(115200);
  delay(1000);
  NetGuard::begin();
#if USE_PIR
  rtc_gpio_deinit((gpio_num_t)PIR_PIN);
  pinMode(PIR_PIN, INPUT_PULLDOWN);
  if (esp_sleep_get_wakeup_cause() == ESP_SLEEP_WAKEUP_EXT1) {
    Serial.println("[DERIN UYKU] PIR hareketi ile uyanildi!");
    lastPresenceMs = millis();
  }
#endif

#if USE_SERVOS
  // Servolar ayri ayri baslatilir: ikisi birden kalkinca cekilen ani akim brownout yapabiliyor
  ledcAttach(SERVO_PAN_PIN, 50, 14);
  curPan = tgtPan = PAN_CENTER;
  curTilt = tgtTilt = TILT_CENTER;
  writePanAngle(PAN_CENTER);
  delay(400);
  ledcAttach(SERVO_TILT_PIN, 50, 14);
  writeTiltAngle(TILT_CENTER);
  delay(300);
#endif

  lastActivity = millis();
  sqMutex = xSemaphoreCreateMutex();

#if USE_TFT
  initTftSafe();
#endif

  setState(IDLE);
  
#if USE_SERVOS
  xTaskCreatePinnedToCore(servoTask, "servo", 4096, NULL, 2, &servoHandle, 1);
#endif

  sonar.begin();
#if USE_SONAR
  sonar.setEnabled(false);  // 01b1e47 akisi: Normal bosta kapali (gurultusuz mic + serbest kafa), konusma/mod/uyku harici acilmaz
#endif

  Serial.printf("PSRAM: %d, boyut: %u\n", psramFound(), ESP.getPsramSize());
  recBuf = (int16_t*)ps_malloc(MAX_SAMPLES * sizeof(int16_t));
  mp3Buf = (uint8_t*)ps_malloc(MP3_MAX);
  pcmA = (int16_t*)ps_malloc(TTS_MAX * sizeof(int16_t));
  pcmB = (int16_t*)ps_malloc(TTS_MAX * sizeof(int16_t));
  outBuf = (int16_t*)ps_malloc(TTS_MAX * sizeof(int16_t));
  
  if (!recBuf || !mp3Buf || !pcmA || !pcmB || !outBuf) Serial.println("PSRAM tamponlari ayrilamadi!");
  if (!LittleFS.begin(true)) Serial.println("LittleFS baslatilamadi");
  loadHwConfigLocal();

// --- Wİ-Fİ BAĞLANTI VE EKRAN BİLGİLENDİRME ---
  if (!wifiMgr.connectStation()) {
    wifiMgr.startConfigPortal();
    
#if USE_TFT
    TftLock lk(1000);
    if (lk.ok) {
      applyTftRotationUnlocked(1);
      tft.fillScreen(0x0000); // Arka plan siyah
      tft.setTextSize(2);
      
      tft.setTextColor(0xF800); // Kırmızı
      tft.setCursor(20, 30);
      tft.print("WIFI BULUNAMADI!"); 
      
      tft.setTextColor(0xFFFF); // Beyaz
      tft.setCursor(20, 70);
      tft.print("Telefondan baglan:");
      
      tft.setTextColor(0xFFE0); // Sarı
      tft.setCursor(20, 100);
      tft.print("Ag: Robot_Kurulum");
      tft.setCursor(20, 130);
      tft.print("Sifre: 12345678");
      
      tft.setTextColor(0xFFFF); // Beyaz
      tft.setCursor(20, 170);
      tft.print("Sonra tarayiciya yaz:");
      
      tft.setTextColor(0x07E0); // Yeşil
      tft.setCursor(20, 200);
      tft.print("192.168.4.1");
    }
#endif
  }
  // --------------------------------------------------------
  configTzTime("<+03>-3", "pool.ntp.org", "time.google.com");
  unsigned long tn = millis();
  while (!timeValid() && millis() - tn < 8000) delay(200);
  Serial.printf("[ZAMAN] %s\n", humanTime().c_str());

  memInitRAM();
  cloudPullAll();
  notifyModesChanged();
  Serial.printf("[DONANIM] Baslangic -> mic=%d, spk=%d, srv=%d, power=%d, modlar=%s\n",
                (int)micEnabled, (int)speakerEnabled, (int)servoEnabled, (int)powerOn, activeModesStr.c_str());
  if (!wifiMgr.inAP && WiFi.status() == WL_CONNECTED) {
    initLocalApiServer();
  }

  robotPairedFlag = (robotOwnerId.length() > 0);
  if (!robotPairedFlag) {
    String pin = robotPairingPin.length() ? robotPairingPin : "849201";
    pairingScreen.show(pin);
    Serial.println("[PAIR] Robot henuz bir hesaba bagli degil. Ekranda QR ve PIN gosteriliyor: " + pin);
  } else {
    // Robot zaten bir hesaba bagli: Ekrandaki eski QR ve yazilari tamamen temizle
    pairingScreen.active = false;
    {
      TftLock lk(1000);
      if (lk.ok) tft.fillScreen(C_BLACK);
    }
    lastL.w = -99; lastR.w = -99; lastColor = 0;
  }

  // Wi-Fi AP kurulum modunda degilse yuz gorevini simdi guvenle baslat
  idleEnteredMs = millis();
  idleActEnd = millis() + 1800;
  nextIdleHeadMs = millis() + 1200;
  lastActivity = millis();
  if (!wifiMgr.inAP && faceHandle == nullptr) {
    xTaskCreatePinnedToCore(faceTask, "face", 8192, NULL, 1, &faceHandle, 1);
  }

  Serial.printf("[VEKTOR] Gemini anahtari: %s\n", strlen(GEMINI_KEY) >= 10 ? "var" : "yok (kelime aramasi kullanilacak)");
  Serial.printf("[BULUT] etkin: %s\n", cloudEnabled() ? "evet" : "hayir (URL/anahtar/WiFi?)");

  spk.setPins(I2S_BCLK, I2S_LRC, I2S_DOUT);
  if (!spk.begin(I2S_MODE_STD, OUT_RATE, I2S_DATA_BIT_WIDTH_16BIT, I2S_SLOT_MODE_STEREO)) {
    Serial.println("Hoparlor baslatilamadi!");
  }

  micBegin();
  calibrate();
  printFx();
  xTaskCreatePinnedToCore(cloudTaskLoop, "CloudTask", 16384, NULL, 1, &cloudTask, 0);
  Serial.println("Hazir. /kafa evet | /kafa hayir | /kafa asagi | /kafa 45,130,hizli,kal | /style ciddi ...");
}
void loop() {
  if (wifiMgr.inAP) {
    wifiMgr.handleClient();
    return;
  }

  wifiMgr.handleClient();                // Yerel LAN API her durumda aninda yanit verir (<15ms)
  handleSerial();
  wifiMgr.watchdog();                    // baglanti koparsa yeniden baglan
  modesTick();                           // Akilli modlar (Odak/Pomodoro+Postur, Bekci, Care, Sleep)

#if USE_SONAR
  // 01b1e47 akisi: Konusma sonrasi 10sn gecince sonari kapat (odak/bekci/care kapaliysa)
  if (sonarConvUntilMs != 0 && millis() > sonarConvUntilMs) {
    sonar.setEnabled(false);
    sonarConvUntilMs = 0;
    Serial.println("[SONAR] konusma penceresi kapandi, sonar kapatildi");
  }
#endif

#if USE_PIR
  // Normal uyku (goz kapama veya saat ekrani) durumunda PIR sensoru aktif olur ve hareketle uyandirir;
  // aktif uyanik bosta beklemede PIR gereksiz yere tetiklenmez.
  {
    static unsigned long sleepWatchSinceMs = 0;
    static unsigned long lastSleepPirMs = 0;
    static int wakePirStreak = 0;
    bool watchWakePir = (robotAsleepNow && !isModeActive("sleep") && powerOn && state == IDLE);
    if (watchWakePir) {
      unsigned long now = millis();
      if (sleepWatchSinceMs == 0) sleepWatchSinceMs = now;
      if (now - sleepWatchSinceMs >= 1800UL && ms_since(lastSleepPirMs) >= 45UL) {
        lastSleepPirMs = now;
        wakePirStreak = (digitalRead(PIR_PIN) == HIGH) ? min(5, wakePirStreak + 1) : 0;
        if (wakePirStreak >= 2) {
          wakePirStreak = 0;
          sleepWatchSinceMs = 0;
          lastActivity = now;
          attentionUntilMs = now + ATTENTION_MS;
          notePresence();
          Serial.println("[UYKU PIR] Hareket algilandi -> Robot uyandiriliyor!");
        }
      }
    } else {
      sleepWatchSinceMs = 0;
      wakePirStreak = 0;
    }
  }
#endif

  if (!powerOn) {
    delay(50);
    return;
  }

  if (appAskReady && state == IDLE) {
    String askText = String(appAskBuf);
    appAskReady = false;
    askText.trim();
    if (askText.startsWith("/")) {
      String out = runConsoleCommand(askText);
      if (out.length()) {
        JsonDocument rd;
        rd["q"] = askText;
        rd["a"] = out;
        rd["seq"] = (uint32_t)(++aiReplySeq);
        String rp; serializeJson(rd, rp);
        realtimeBroadcastEvent("ai_reply", rp);
      }
    } else if (askText.length() > 0) {
      askAndSpeak(askText);
    }
  }

  if (appSayReady && state == IDLE) {
    String say = String(appSayBuf);
    appSayReady = false;
    speak(say);
  }

  if (state == IDLE) {
    checkDueAlarms();
  }

  if (state != IDLE) lastActivity = millis();

  if (state == IDLE || state == LISTENING) micTask();

  if (state == LISTENING && ms_since(stateSinceMs) > 14000UL) {
    Serial.println("[BEKCI] dinleme 14 sn'yi asti, IDLE'a donuluyor");
    stopAll();
  }

  if (state == IDLE && ms_since(tBrain) > 3000) { tBrain = millis(); brainTick(); }

#if ENABLE_SLEEP
  // Derin uyku: Uzun sure (12 dk) ses veya PIR hareketi yoksa tamamen kapanip derin uykuya gec
  if (state == IDLE && 
      ms_since(lastActivity) > DEEP_SLEEP_AFTER_MS && 
      (lastPresenceMs == 0 || ms_since(lastPresenceMs) > DEEP_SLEEP_AFTER_MS)) {
    Serial.println("[DERIN UYKU] Uzun sure hareket/ses yok, robot tamamen kapaniyor (PIR ile uyanacak)");
    goToSleep();
  }
#endif

  if (state == SPEAKING) {
    pumpAudio();
    if (!playing) {
      if (qHead < qCount) { if (!prepareNextChunk()) speechDone("TTS parcasi basarisiz"); }
      else speechDone("ses bitti");
    }
    if (state == SPEAKING && ms_since(tSpeakStart) > 40000) speechDone("40 sn zaman asimi");
  }
}