# Cihaz Devre & Bağlantı Şeması Hazırlama Rehberi

Bu rehber, **[Kisisel_Asistan_Sunum.pptx](Kisisel_Asistan_Sunum.pptx)** sunumunun **4. Slaytındaki (Donanım Mimarisi & Bağlantı Şeması)** görsel alanına ekleyeceğiniz devre bağlantı fotoğrafını ücretsiz ve pratik şekilde hazırlamanız için hazırlanmıştır.

> **Önemli Donanım Notu:** Sistem doğrudan prizden (5V USB güç adaptörü) beslenir; modüller arası tüm bağlantılar jumper kablolar ile doğrudan pinlere yapılır.

---

## 1. En İyi Ücretsiz Web Siteleri (Öneri Sırasıyla)

### A) Cirkit Designer *(Sunum Görseli İçin En İyisi)*
- **Adres:** https://app.cirkitdesigner.com
- **Neden Kullanılmalı?** Doğrudan tarayıcıda çalışır (kurulum gerektirmez). Gerçekçi renkli bileşen görselleri (ESP32-S3, HC-SR04, HC-SR501 PIR, INMP441, MAX98357A, SPI TFT, MG90S servo, kondansatör) içerir ve kabloları renkli/eğimli şekilde çok net çizer.
- **Nasıl Yapılır?**
  1. Ücretsiz hesap açıp **"New Project"** diyin.
  2. Sağ paneldeki **Components** sekmesinden şu bileşenleri sahneye sürükleyin:
     - `ESP32-S3` (veya `ESP32-S3-DevKitC`)
     - `2.8" SPI TFT Display` (`ILI9341` / `ST7789`)
     - `INMP441 Microphone`
     - `MAX98357A I2S Amplifier` + `Speaker 3W`
     - `HC-SR04 Ultrasonic Sensor` (2 adet)
     - `HC-SR501 PIR Motion Sensor` + `RCWL-0516 Microwave Radar`
     - `MG90S Micro Servo` (2 adet)
     - `Electrolytic Capacitor (1000uF)` ve `Resistors` (Echo 5V→3.3V bölücü için)
  3. Aşağıdaki **2. Bölümdeki Pin Tablosuna** göre pinlerin üzerine tıklayıp kabloları doğrudan bağlayın.
  4. Sağ üstten **Export → PNG Image** (yüksek çözünürlük / beyaz veya açık arka plan) seçeneğiyle görseli indirin.

### B) Wokwi *(Ücretsiz Online ESP32-S3 Simülatör & Şema)*
- **Adres:** https://wokwi.com/projects/new/esp32-s3
- **Neden Kullanılmalı?** Kurulumsuz çalışır; `ESP32-S3`, `ILI9341 TFT`, `HC-SR04`, `PIR` ve `Servo` hazır olarak bulunur ve kablolar doğrudan modülden ESP32-S3 pinlerine çizilebilir.

### C) Draw.io (diagrams.net) veya Canva *(Hızlı & Okunaklı Blok Bağlantı Şeması)*
- **Adres:** https://app.diagrams.net
- Açık beyaz arka planlı bir şemada modül görsellerini yerleştirip renkli oklarla doğrudan GPIO pin numaralarını gösterebilirsiniz.

### D) EasyEDA / Flux.ai *(Mühendislik Şematiği)*
- **Adres:** https://easyeda.com veya https://www.flux.ai
- Klasik elektronik mühendisliği çizgili şematik (schematic) görünümü için kullanılabilir.

---

## 2. Birebir Pin & Kablo Bağlantı Tablosu (`Config.h` ile %100 Uyumlu)

| Donanım Modülü | Modül Pini | ESP32-S3 GPIO / Hat | Açıklama / Not |
| :--- | :--- | :--- | :--- |
| **2.8" SPI TFT Ekran** (`ILI9341` / `ST7789`) | `DC` / `A0` | **GPIO 9** | Veri / Komut seçimi |
| | `CS` | **GPIO 10** | SPI Chip Select (12 MHz) |
| | `MOSI` / `SDI` | **GPIO 11** | SPI Veri |
| | `SCK` / `CLK` | **GPIO 12** | SPI Saat |
| | `RST` / `RESET` | **GPIO 13** | Donanım Sıfırlama |
| | `VCC` / `LED` | **3.3V** | `GND` → Ortak GND |
| **INMP441 I2S Mikrofon** | `SCK` | **GPIO 4** | I2S Bit Clock (16 kHz) |
| | `WS` | **GPIO 5** | I2S Word Select |
| | `SD` | **GPIO 6** | I2S Ses Verisi |
| | `L/R` | **GND** | Sol kanal seçimi |
| | `VDD` | **3.3V** | `GND` → Ortak GND |
| **MAX98357A I2S Amfi + Hoparlör** | `BCLK` | **GPIO 15** | I2S Bit Clock (24 kHz) |
| | `LRC` | **GPIO 16** | I2S L/R Clock |
| | `DIN` | **GPIO 7** | `I2S_DOUT` ses çıkışı |
| | `VIN` | **5V** | `GND` → Ortak GND |
| | `SPK + / -` | **3W Hoparlör** | Doğrudan hoparlör uçları |
| **Metal Dişli Servo Motorlar (MG90S)** | Pan (Yatay) `PWM` | **GPIO 18** | 0° Sağ • 100° Merkez • 180° Sol |
| | Tilt (Dikey) `PWM` | **GPIO 17** | 60° Aşağı • 90° Merkez • 160° Yukarı |
| | `VCC (Kırmızı)` | **5V** | `GND (Kahve/Siyah)` → Ortak GND |
| **Sol HC-SR04 Sonar (90° Sol)** | `TRIG` | **GPIO 42** | 1 MHz Donanımsal RMT TX |
| | `ECHO` | **GPIO 41** | **5V→3.3V Direnç Bölücü** üzerinden |
| | `VCC / GND` | **5V / GND** | RMT RX (2.5µs glitch filtreli) |
| **Sağ HC-SR04 Sonar (90° Sağ)** | `TRIG` | **GPIO 40** | 1 MHz Donanımsal RMT TX |
| | `ECHO` | **GPIO 39** | **5V→3.3V Direnç Bölücü** üzerinden |
| | `VCC / GND` | **5V / GND** | 90° açılı yerleşim |
| **HC-SR501 PIR Sensör** | `OUT` | **GPIO 2** | Dijital varlık & Deep Sleep uyandırma |
| | `VCC / GND` | **5V / GND** | - |
| **RCWL-0516 Mikrodalga Radar** | `OUT` | **GPIO 2** *(veya yedek GPIO)* | Doppler radar tabanlı ek hareket/varlık algılama |
| | `VIN / GND` | **5V / GND** | - |
| **Güç Beslemesi & Koruma** | `Doğrudan Priz 5V USB` | **5V & Ortak GND** | `5V ↔ GND` arasına **35V 1000µF Kondansatör** paralel bağlanır (akım darbesi ve ekran beyazlamasını önler) |

---

## 3. Sunuma Ekleme Adımları

1. Seçtiğiniz siteden (`Cirkit Designer` vb.) bağlantıyı çizdikten sonra **PNG** olarak dışa aktarın (beyaz sunum temasıyla uyumlu olması için açık/beyaz arka plan önerilir).
2. Kablo renklerinde karışıklık olmaması için şu standardı koruyun:
   - **Kırmızı:** `5V` Besleme
   - **Turuncu:** `3.3V` Besleme
   - **Siyah:** `GND` (Ortak Şase)
   - **Mavi / Yeşil / Sarı / Mor:** Veri, I2S, SPI ve PWM hatları
3. **[Kisisel_Asistan_Sunum.pptx](Kisisel_Asistan_Sunum.pptx)** dosyasını PowerPoint'te açıp **4. Slayt**taki *"CİHAZ BAĞLANTI ŞEMASI FOTOĞRAFI BURAYA EKLENECEK"* kutusunun üzerine **`Ekle → Resimler → Bu Cihazdan`** diyerek görseli yerleştirin.
