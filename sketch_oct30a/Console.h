#pragma once
// Seri monitor komutlari ve (opsiyonel) derin uyku
// ================= DERIN UYKU =================
#if ENABLE_SLEEP
void goToSleep() {
  Serial.println("[DERIN UYKU] Uykuya hazirlaniliyor...");
  consolidate();
  if (timeValid())
    lastSeenEpoch = nowEpoch();
  memSave();

#if USE_TFT
  Serial.println("[DERIN UYKU] Ekran uyutuluyor (DISPOFF + SLPIN)...");
  tftPaused = true;
  {
    TftLock lk(1500);
    if (lk.ok) {
      tft.fillScreen(C_BLACK);
      tft.enableDisplay(false);       // ST7789 DISPOFF (0x28)
      tft.sendCommand((uint8_t)0x10); // ST7789 SLPIN (0x10) donanim uyku komutu
    }
  }
  if (faceHandle)
    vTaskSuspend(faceHandle);
  // Deep sleep sirasinda ekranin reset yememesi ve beyaza donmemesi icin CS ve
  // RST pinlerini kitle
  digitalWrite(TFT_CS, HIGH);
  digitalWrite(TFT_RST, HIGH);
  gpio_hold_en((gpio_num_t)TFT_CS);
  gpio_hold_en((gpio_num_t)TFT_RST);
  gpio_deep_sleep_hold_en();
#endif

  if (servoHandle)
    vTaskSuspend(servoHandle);
  saveHwConfigLocal();

  Serial.printf(
      "[DERIN UYKU] PIR durumu: %d (HIGH ise max 5 sn bekleniyor)...\n",
      digitalRead(PIR_PIN));
  unsigned long pirWaitStart = millis();
  while (digitalRead(PIR_PIN) == HIGH && (millis() - pirWaitStart < 5000)) {
    delay(100);
  }

  Serial.println("[DERIN UYKU] PIR RTC wake-up kuruluyor...");
  pinMode(PIR_PIN, INPUT_PULLDOWN);
  rtc_gpio_init((gpio_num_t)PIR_PIN);
  rtc_gpio_set_direction((gpio_num_t)PIR_PIN, RTC_GPIO_MODE_INPUT_ONLY);
  rtc_gpio_pulldown_en((gpio_num_t)PIR_PIN);
  rtc_gpio_pullup_dis((gpio_num_t)PIR_PIN);
  esp_sleep_pd_config(ESP_PD_DOMAIN_RTC_PERIPH, ESP_PD_OPTION_ON);
  esp_sleep_enable_ext1_wakeup_io(1ULL << PIR_PIN, ESP_EXT1_WAKEUP_ANY_HIGH);

  Serial.println("[DERIN UYKU] ESP32 derin uykuya geciyor! Odaya girildiginde "
                 "PIR ile uyanacak.");
  Serial.flush();
  delay(100);
  esp_deep_sleep_start();
}
#else
void goToSleep() {}
#endif

// ================= MERKEZI KONSOL KOMUT MOTORU =================
// Hem Seri Port'tan hem de Mobil Uygulama / Supabase'den gelen komutlari ortak
// calistirir
String runConsoleCommand(String s) {
  s.trim();
  if (!s.length())
    return "";
  Serial.printf("[KONSOL ISLECI] %s\n", s.c_str());
  stopAll();

  if (s == "dur")
    return "Robot durduruldu.";
  if (s == "ton") {
    playTestTone();
    return "Test tonu calindi.";
  }

  if (s == "/restart" || s == "restart" || s == "/reboot" || s == "reboot") {
    saveHwConfigLocal();
    Serial.println("[SISTEM] Yeniden baslatiliyor (ESP.restart)...");
    Serial.flush();
    delay(200);
    ESP.restart();
    return "ESP32 yeniden baslatiliyor...";
  }

#if USE_TFT
  if (s == "/reinit" || s == "/ekran" || s == "ekran") {
    reinitTft();
    lastL.w = -99;
    lastR.w = -99;
    lastColor = 0;
    return "TFT ekran yeniden baslatildi.";
  }
  if (s.startsWith("/madctl ")) {
    uint8_t v = (uint8_t)strtol(s.substring(8).c_str(), nullptr, 16);
    setRawMadctl(v);
    {
      TftLock lk(1000);
      if (lk.ok) {
        tft.fillScreen(C_BLACK);
        tft.setTextSize(2);
        tft.setTextColor(C_YELLOW);
        tft.setCursor(20, 50);
        tft.printf("MADCTL: 0x%02X", v);
        tft.setTextColor(C_WHITE);
        tft.setCursor(20, 90);
        tft.print("TEST: ABC 123 Robot");
      }
    }
    return "MADCTL ayarlandi: 0x" + String(v, HEX);
  }
  if (s == "/mirror") {
    static uint8_t mirrorMode = 0;
    mirrorMode = (mirrorMode + 1) % 4;
    uint8_t modes[] = {0x20, 0x60, 0xA0, 0xE0};
    setRawMadctl(modes[mirrorMode]);
    {
      TftLock lk(1000);
      if (lk.ok) {
        tft.fillScreen(C_BLACK);
        tft.setTextSize(2);
        tft.setTextColor(C_GREEN);
        tft.setCursor(20, 50);
        tft.printf("MOD %d (0x%02X)", mirrorMode, modes[mirrorMode]);
      }
    }
    return "Ayna modu degistirildi: " + String(mirrorMode);
  }
#endif

  // ---- Servo Motor Komutlari ----
  if (s.startsWith("/aci ")) {
    if (!servoEnabled) {
      return "Servolar kapali (son konum korunuyor: pan=" + String(curPan, 1) +
             ", tilt=" + String(curTilt, 1) + ").";
    }
    int sp = s.indexOf(' ', 5);
    if (sp > 0) {
      float p = s.substring(5, sp).toFloat();
      float t = s.substring(sp + 1).toFloat();
      lockHeadAt(p, t, 110.0f, 300.0f);
      return "Yeni aci pan=" + String(tgtPan, 1) +
             ", tilt=" + String(tgtTilt, 1);
    }
    return "Gecersiz aci komutu. Ornek: /aci 90 90";
  }
  if (s.startsWith("/kafa ")) {
    userLookRequest = true; // seri komut = kullanici istegi: "kal" kilitler
    String gesture = s.substring(6);
    applyHeadByName(gesture);
    return "Kafa hareketi uygulandi: " + gesture;
  }
  if (s.startsWith("/servohiz ")) {
    servoMaxSpeed =
        constrain(s.substring(10).toFloat(), 15.0f, SERVO_ABS_MAX_SPEED);
    servoMaxAccel = constrain(servoMaxSpeed * 2.2f, 40.0f, 220.0f);
    return "Servo hiz: " + String(servoMaxSpeed, 1) + " deg/s";
  }
  if (s.startsWith("/sonar")) {
    String a = s.substring(6);
    a.trim();
    if (a.startsWith("test")) {
      sonar.selfTest();
      return "Sonar self-test tamamlandi.";
    }
    if (a.startsWith("recal") || a.startsWith("kal")) {
      pcSensorSide = 0;
      postureBad = false;
      pcDistCm = 999.0f;
      humanDistCm = 999.0f;
      sonarRecalibrateReq = true;
      return "90 derece PC/Insan sonar kalibrasyonu baslatildi.";
    }
    if (a.startsWith("log")) {
      bool on = a.indexOf("on") >= 0;
      sonar.setDebug(on);
      return on ? "Sonar log ACIK" : "Sonar log KAPALI";
    }
    if (a.startsWith("on"))
      sonar.setEnabled(true);
    else if (a.startsWith("off"))
      sonar.setEnabled(false);
    sonar.printStatus();
    return "Sonar durumu: " + String(sonar.enabled() ? "ETKIN" : "DEVRE DISI") +
           " | Ham L/R: " + String(sonar.rawLeftCm(), 0) + "/" +
           String(sonar.rawRightCm(), 0) + " cm" + " | PC=" +
           String(pcSensorSide == 1 ? "SOL"
                                    : (pcSensorSide == 2 ? "SAG" : "OTO")) +
           " | Gorunur: " + String(sonar.userVisible() ? "EVET" : "HAYIR");
  }
  if (s.startsWith("/pomo")) {
    String a = s.substring(5);
    a.trim();
    if (a == "start" || a == "baslat")
      pomoCmdPending = 1;
    else if (a == "pause" || a == "duraklat")
      pomoCmdPending = 2;
    else if (a == "resume" || a == "devam")
      pomoCmdPending = 3;
    else if (a == "break" || a == "dinlen")
      pomoCmdPending = 4;
    else if (a == "reset" || a == "sifirla")
      pomoCmdPending = 5;
    return "Pomodoro komutu uygulandi: " + a;
  }
  if (s.startsWith("/sunum") || s.startsWith("/pres")) {
    int sp = s.indexOf(' ');
    String a = (sp > 0) ? s.substring(sp + 1) : "";
    a.trim();
    a.toLowerCase();
    if (a == "on" || a == "ac" || a == "1") {
      if (!isModeActive("focus"))
        activeModesStr += (activeModesStr.length() ? ",focus" : "focus");
      presentationMode = true;
      notifyModesChanged();
      saveHwConfigLocal();
      return "Sunum Modu (Air-Gesture) ACIK. Pomodoro/postur kapatildi.";
    }
    if (a == "off" || a == "kapat" || a == "0") {
      presentationMode = false;
      notifyModesChanged();
      saveHwConfigLocal();
      return "Sunum Modu KAPALI.";
    }
    if (a == "swap") {
      gestureSwapDir = !gestureSwapDir;
      saveHwConfigLocal();
      return String("Air-Gesture yonu: ") + (gestureSwapDir
                                                 ? "SAG->SOL=Ileri (Ters)"
                                                 : "SOL->SAG=Ileri (Normal)");
    }
    if (a.startsWith("hold ")) {
      String h = a.substring(5);
      h.trim();
      if (h == "lock" || h == "kilit")
        presentationHoldAction = 2;
      else if (h == "black" || h == "siyah")
        presentationHoldAction = 1;
      else
        presentationHoldAction = 0;
      saveHwConfigLocal();
      return "1 sn hold aksiyonu guncellendi.";
    }
    if (a.startsWith("test")) {
      int code = 1, gt = 1;
      if (a.indexOf("prev") >= 0 || a.indexOf("geri") >= 0) {
        code = 2;
        gt = 2;
      } else if (a.indexOf("lock") >= 0 || a.indexOf("kilit") >= 0) {
        code = 5;
        gt = 3;
      } else if (a.indexOf("black") >= 0 || a.indexOf("siyah") >= 0) {
        code = 4;
        gt = 3;
      } else if (a.indexOf("stop") >= 0 || a.indexOf("dur") >= 0) {
        code = 3;
        gt = 3;
      }
      gestureLastType = gt;
      gestureLastDeltaMs = (gt == 3) ? 1000 : 120;
      gestureLastEventMs = millis();
      gestureSeq++;
      pendingGestureDtMs = (int)gestureLastDeltaMs;
      pendingGestureCode = code;
      pendingGestureSetMs = millis();
      if (cloudTask)
        xTaskNotifyGive(cloudTask);
      return "Test gesture gonderildi (" + a + ").";
    }
    return String("Sunum Modu: ") +
           (isPresentationActive() ? "ACIK" : "KAPALI") +
           " | Hold=" + String((int)presentationHoldAction) +
           " | Swap=" + String(gestureSwapDir ? "EVET" : "HAYIR");
  }

  if (s.startsWith("/care") || s.startsWith("/saglik")) {
    String a = s.substring(s.indexOf(' ') > 0 ? s.indexOf(' ') + 1 : s.length());
    a.trim();
    a.toLowerCase();
    if (a == "su" || a == "water") {
      careTestReq = 1;
      return "Su icme uyarisi (su damlasi animasyonu) tetiklendi.";
    }
    if (a == "esneme" || a == "stretch") {
      careTestReq = 2;
      return "Esneme molasi uyarisi (esneme animasyonu) tetiklendi.";
    }
    int sp = a.indexOf(' ');
    if (sp > 0) {
      int wMin = a.substring(0, sp).toInt();
      int sMin = a.substring(sp + 1).toInt();
      if (wMin >= 1 && wMin <= 180) {
        careWaterMin = wMin;
        careIntervalMin = wMin;
        careWaterRemSec = (uint32_t)wMin * 60UL;
      }
      if (sMin >= 1 && sMin <= 180) {
        careStretchMin = sMin;
        careStretchRemSec = (uint32_t)sMin * 60UL;
      }
      saveHwConfigLocal();
      queueSafeRtHelloNow();
      return "Saglik araliklari guncellendi -> Su: " + String(careWaterMin) +
             " dk | Esneme: " + String(careStretchMin) + " dk";
    }
    return "Saglik Modu -> Su: " + String(careWaterMin) + " dk (kalan " +
           String(careWaterRemSec) + " sn) | Esneme: " +
           String(careStretchMin) + " dk (kalan " +
           String(careStretchRemSec) + " sn)";
  }
  if (s == "/rtos" || s == "/sys" || s == "/cpu") {
    return buildRtosReportText();
  }
  if (s == "/hw") {
    return "mic=" + String((int)micEnabled) +
           " spk=" + String((int)speakerEnabled) +
           " srv=" + String((int)servoEnabled) +
           " pwr=" + String((int)powerOn) + " mod=" + activeModesStr +
           " state=" + String(stateName(state)) +
           " sonar=" + String((int)sonar.enabled()) +
           " nf=" + String((int)noiseFloor) + " thr=" + String((int)threshold) +
           " pan=" + String(curPan, 0) + "->" + String(tgtPan, 0) +
           " tilt=" + String(curTilt, 0) + "->" + String(tgtTilt, 0);
  }
  if (s == "/reset") {
    histClear();
    sessionLog = "";
    sessionTurns = 0;
    return "Gecici konusma gecmisi silindi.";
  }
  if (s == "/models") {
    listModels();
    return "Groq modelleri listelendi (Seri porta bakiniz).";
  }
  if (s == "/time") {
    return "Sistem Saati: " + humanTime();
  }
  if (s == "/mem") {
    printMem();
    return "Hafiza: " + String(nRecs) + " kayit aktif.";
  }
  if (s == "/days") {
    printDays();
    return "Ozel Gunler: " + String(nDays) + " gun kayitli.";
  }
  if (s == "/brain") {
    printBrain();
    return "Brain durumu döküldü (Seri porta bakiniz).";
  }
  if (s == "/undo") {
    return "Geri alindi: " + memUndo();
  }
  if (s == "/cloudsync") {
    cloudForceAll();
    for (int i = 0; i < nRecs; i++)
      cloudUpsertRec(i);
    cloudSyncDays();
    cloudSyncFollowups();
    cloudPushState();
    return String(nRecs) + " ani, " + String(nDays) + " ozel gun, " +
           String(nFu) + " takip senkronlandi.";
  }
  if (s == "/cloudpull") {
    cloudPullAll();
    return "Buluttan tum veriler basariyla cekildi.";
  }

  // PC Ajanina Otonom Gorev Emretme (/ajan-yap)
  if (s == "/wake" || s.startsWith("/wake ") || s == "/wol" ||
      s.startsWith("/wol ")) {
    int sp = s.indexOf(' ');
    String mac = (sp > 0) ? s.substring(sp + 1) : "";
    mac.trim();
    return sendWakeOnLan(mac);
  }
  if (s.startsWith("/ajan-yap ") || s.startsWith("/ajanyap ") ||
      s.startsWith("/pc ")) {
    int sp = s.indexOf(' ');
    String task = (sp >= 0) ? s.substring(sp + 1) : "";
    task.trim();
    if (!task.length())
      return "Kullanim: /ajan-yap <yapilacak gorev>";
    return cloudSendPcCommand(task);
  }
  if (s.startsWith("/face ")) {
    int e = s.substring(6).toInt();
    currentEmotion = constrain(e, 0, 8);
    emotionSetMs = millis();
    setEmotionPose(currentEmotion, tgtL, tgtR);
    idleActEnd = millis() + 6000;
    applyHeadFromEmotion(currentEmotion);
    return "Yuz ifadesi ayarlandi: " + String(currentEmotion);
  }
  if (s == "/sleep" || s == "/saat") {
    idleAct = A_SLEEP;
    idleActEnd = millis() + 10000;
    sleepSinceMs = millis() - CLOCK_AFTER_SLEEP_MS + 2000;
    setEmotionPose(0, tgtL, tgtR);
    tgtL.h = tgtR.h = 3;
    return "Saat ekranina gecildi.";
  }
#if ENABLE_SLEEP
  if (s == "/deepsleep" || s == "deepsleep") {
    goToSleep();
    return "Derin uykuya gecildi.";
  }
#endif
  if (s.startsWith("/prompt ")) {
    return buildSystem(s.substring(8), false);
  }
  if (s == "/wipe evet") {
    nRecs = 0;
    nDays = 0;
    nFu = 0;
    lastCheckinDate = "";
    sessionLog = "";
    sessionTurns = 0;
    histClear();
    purgeLocalFiles();
    cloudWipeAll();
    return "Tum yerel RAM ve bulut hafizasi sifirlandi.";
  }
  if (s == "/wipe") {
    return "TUM hafizayi silmek icin: /wipe evet";
  }
  if (s == "/muse") {
    spontaneousSpeak(R_MUSE);
    return "Kairon muse konusmasi baslatildi.";
  }
  if (s.startsWith("/remember ")) {
    return rememberNote(s.substring(10));
  }
  if (s.startsWith("/forget ")) {
    return forgetBest(s.substring(8));
  }
  if (s.startsWith("/day ")) {
    return addDayFromSpec(s.substring(5));
  }
  if (s.startsWith("/style ")) {
    String resp = applyStyleByName(s.substring(7));
    return "Tarz guncellendi: " + String(STYLE_NAMES[styleMode]) + " (" + resp +
           ")";
  }
  if (s.startsWith("/say ")) {
    String textToSay = cleanForTTS(s.substring(5));
    if (textToSay.length() > 0) {
      strncpy(appSayBuf, textToSay.c_str(), sizeof(appSayBuf) - 1);
      appSayBuf[sizeof(appSayBuf) - 1] = 0;
      appSayReady = true;
    }
    return "Seslendiriliyor: " + s.substring(5);
  }
  if (s.startsWith("/vol ")) {
    volume = constrain(s.substring(5).toFloat(), 0.0f, 1.0f);
    printFx();
    return "Ses seviyesi: %" + String((int)(volume * 100));
  }
  if (s == "/qr" || s == "/pair" || s == "/qr reset" || s == "/pair reset") {
    bool forceReset = (s.indexOf("reset") >= 0);
    if (!forceReset && pairingScreen.active) {
      pairingScreen.leave();
      lastL.w = -99;
      lastR.w = -99;
      lastColor = 0;
      setEmotionPose(1, tgtL, tgtR);
      return "QR ekrani kapatildi, robot yuzu geri geldi.";
    } else {
      if (forceReset) {
        robotOwnerId = "";
        robotPairedFlag = false;
      }
      String pin =
          forceReset ? String(random(100000, 999999))
                     : (robotPairingPin.length() ? robotPairingPin : "849201");
      robotPairingPin = pin;
      if (cloudEnabled()) {
        String p =
            forceReset
                ? ("{\"owner_id\":null,\"pairing_token\":\"" + pin + "\"}")
                : ("{\"pairing_token\":\"" + pin + "\"}");
        supaEnqueue("PATCH", "robot_state?id=eq.1", p, 30010, false);
      }
      pairingScreen.show(pin);
      return (forceReset ? "Eslesme sifirlandi. Yeni QR/PIN: "
                         : "QR ekrani acildi. PIN: ") +
             pin;
    }
  }
  if (s == "/unpair" || s == "/eslesme-sifirla") {
    robotOwnerId = "";
    robotPairedFlag = false;
    robotPairingPin = String(random(100000, 999999));
    saveHwConfigLocal();
    if (cloudEnabled()) {
      String r;
      supaRequest("robot_state?id=eq.1", "PATCH",
                  "{\"owner_id\":null,\"pairing_token\":\"" + robotPairingPin +
                      "\"}",
                  r);
    }
    pairingScreen.show(robotPairingPin);
    return "Robot hesaptan ayrildi. Yeni QR ve PIN (" + robotPairingPin +
           ") ile mobilden eslestirebilirsiniz.";
  }
  if (s == "/net" || s.startsWith("/net ") || s == "/ag" ||
      s.startsWith("/ag ") || s == "/lan" || s.startsWith("/lan ")) {
    int sp = s.indexOf(' ');
    String arg = (sp > 0) ? s.substring(sp + 1) : "";
    return calibratePcNetwork(arg);
  }
  if (s == "/owner") {
    String msg = robotOwnerId.length() ? ("Robot UUID: " + robotOwnerId)
                                       : "Robot hesaba bagli degil";
    if (pcOwnerId.length()) {
      msg += " | PC UUID: " + pcOwnerId;
      if (robotOwnerId.length() && pcOwnerId != robotOwnerId) {
        msg += " [UYARI: HESAPLAR FARKLI! /unpair ile esitleyin]";
      }
    }
    return msg;
  }

  // Varsayilan: Soru olarak yapay zekaya ilet
  // NOT: Bu fonksiyon CloudTask'tan (16KB yigin) cagirilabilir.
  // askAndSpeak() ise TTS (minimp3 ~30KB yigin) gerektirdiginden
  // CloudTask'ta stack-overflow yapabilir. Bu yuzden soruyu
  // appSayBuf uzerinden ana loop'a devrediyoruz.
  // Seri porttan gelen komutlar handleSerial() uzerinden 32KB yiginla calisir,
  // sorun yok.
  return "Bilinmeyen komut: " + s;
}

// ================= SERIAL PORT YOKLAMA =================
void handleSerial() {
  if (!Serial.available())
    return;
  String s = Serial.readStringUntil('\n');
  s.trim();
  if (!s.length())
    return;

  // Seri portta / ile baslamayan metin dogrudan yapay zekaya sorulur (32KB loop
  // yigini, guvenli)
  if (!s.startsWith("/")) {
    askAndSpeak(s);
    Serial.printf("[KONSOL] Soru yapay zekaya iletildi: %s\n", s.c_str());
    return;
  }

  String result = runConsoleCommand(s);
  if (result.length()) {
    Serial.printf("[KONSOL] %s\n", result.c_str());
  }
}
