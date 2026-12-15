**Ad Soyad, Sınıf ve Numara:** Nazarali Umurkulov - [Sınıf / Şube] - [Öğrenci Numaranız]

**Ödev Konusu Başlığı :**
ESP32-S3 Tabanlı, Bulut Yapay Zeka ve Çoklu Sensör Füzyonu Entegrasyonlu Otonom Kişisel Masaüstü Asistan, PC Otomasyon Ajanı ve Mobil Telemetri Ekosistemi

---

**Yapılacak Ödevin Amacı :**
Bu proje piyasadaki ticari ürünlerle rekabet etmekten ziyade tamamen kişisel günlük ihtiyaçlardan doğan, el yapımı bir yardımcı sistem geliştirme amacıyla ortaya çıkmıştır. Gün içinde bilgisayar başında veya başka bir işle meşgulken elleri ve odağı bozmadan robota doğrudan seslenerek görev devretmek, sözlü notlar aldırmak, zamanı gelince hatırlatma ve uyarılar almak, göz sağlığını korumak ve çalışma ortamını takip ettirmek hedeflenmiştir.

Geliştirilecek sistemde **ESP32-S3** mikrodenetleyicisi doğrudan prizden güç alarak internet üzerinden bulut yapay zeka ve veritabanı servislerine (Groq Whisper STT, Groq LLM, Google TTS ve Supabase Cloud PostgreSQL/Realtime) bağlanan bir IoT istemcisi olarak çalışacaktır. Sistem; sesli komutları anlayıp robotik ses ve animasyonlu TFT göz ifadeleriyle yanıt vermenin yanında, çift ultrasonik sensör, PIR ve mikrodalga radar verileriyle göz sağlığı takibi, temassız sunum (Air-Gesture) kontrolü, oda güvenliği, gece uyku analizi ile bağımsız su/esneme hatırlatıcılarını yürütecektir. Ayrıca internet/bulut kuyruğu üzerinden Windows bilgisayardaki PC otomasyon ajanıyla güvenli (`HMAC-SHA256`) haberleşerek PDF/doküman özetleme, ekran okuma ve masaüstü düzenleme görevlerini üstlenecek; ileri aşamada ise ev içi akıllı cihazlara bağlanarak Alexa benzeri tam otonom akıllı ev asistanına dönüştürülebilecek şekilde tasarlanmıştır.

---

**Fonksiyonel İşlevleri :**
* **İnternet Üzerinden Doğal Türkçe Sesli Etkileşim:** Başka bir işle meşgulken seslenildiğinde INMP441 I2S dijital mikrofondan alınan sesin Wi-Fi üzerinden bulut tabanlı Konuşmadan Metne (Groq Whisper STT) ve Büyük Dil Modeli (Groq Qwen LLM) servislerine gönderilmesi; üretilen yanıtın dijital sinyal işleme (Time-Compress ve Ring-Modulation DSP) ile MAX98357A amfi ve 3W hoparlörden seslendirilmesi.
* **Not Alma, Bulut Vektör Hafızası ve Sesli Hatırlatıcılar:** Sözlü olarak söylenen kişisel notların ve özel günlerin Supabase Cloud (`pgvector`) vektör veritabanında saklanması; "5 dakika sonra hatırlat" veya belirli bir saat bildirildiğinde robot ekranı, sesli uyarı ve mobil bildirimle zamanlı alarm çalıştırılması.
* **Parametrik Duygu İfadeleri ve 2 Eksenli Kafa Takibi:** 2.8 inç SPI TFT ekranda akışkan göz animasyonları (mutlu, üzgün, kızgın, meraklı, şaşkın, uykulu), 6 kişilik üslubu ve 2 adet metal dişli servo motor ile yumuşak sönümlü (smooth-damp) yatay/dikey kafa yönlendirme sağlanması.
* **Donanımsal RMT Çift Ultrasonik Kalibrasyonu ve Göz Sağlığı Koruması (Odak Modu):** 90 derece açıyla konumlandırılmış iki adet HC-SR04 sensörünün CPU döngüsü harcamadan ESP32-S3 RMT donanım zamanlayıcılarıyla (1 MHz) ölçülmesi; açılışta bilgisayarı ve kullanıcıyı otomatik ayırt etmesi; ekrana 35 cm'den fazla 5 saniye kesintisiz yaklaşmada "Göz Sağlığı Uyarısı" vermesi, 70 cm üzerine uzaklaşmada Pomodoro sayacını otomatik duraklatması.
* **Temassız El Hareketi ile Sunum Kontrolü (Air-Gesture):** İki ultrasonik sensör arasındaki zaman farkını ($\Delta t$) ölçerek elin sağa/sola geçiş yönüne göre bilgisayardaki PowerPoint slaytlarını ilerletmesi/geri alması, 1 saniye yakın tutmada ise sunumu durdurma veya PC ekranını kilitleme komutunu göndermesi.
* **Bekçi & Alan Güvenliği Modu:** HC-SR501 PIR ve RCWL-0516 mikrodalga radar destekli hareket tespitiyle yanlış alarmları önleyerek mesafe ölçümü yapması, bulut günlüğüne kaydetmesi ve mobil uygulamaya anlık Push Bildirim göndermesi.
* **Gece & Uyku Analizi Modu:** Ekranı düşük parlaklıklı saat görünümüne geçirerek gece boyunca PIR sensörüyle hareketli ve sakin uyku aralıklarını bulut veritabanında kaydetmesi ve uyandırma alarmlarını mesafe duyarlı şekilde tekrarlaması.
* **Sağlık & Refakatçi Modu (Bağımsız Su ve Esneme Takibi):** Masa başı varlığı boyunca Su İçme ve Esneme hatırlatıcılarını ayrı sayaçlarla takip edip süresi dolduğunda TFT ekranda su damlası/dolu bardak ve esneyen figür animasyonları göstererek sesli ve mobil uyarı üretmesi.
* **İnternet Üzerinden Otonom PC Otomasyonu ve PDF/Ekran Özetleme:** Bulut görev kuyruğu üzerinden Windows bilgisayardaki Python ajanına güvenli komut ileterek PDF ve belgeleri bulup içeriklerini özetlemesi, aktif açık ekranı/IDE sekmesini OCR + AI ile özetleyip mobil gelen kutusuna yollaması, Word/PDF dönüştürmesi, dağınık masaüstü simgelerini alfabetik veya kategoriye göre hizalaması, Telegram üzerinden dosya göndermesi ve Wake-on-LAN (WoL) ile bilgisayarı uyandırması.
* **Bulut Tabanlı Mobil Kontrol ve Canlı Telemetri:** Flutter mobil uygulamasıyla QR/PIN eşleştirme, eşzamanlı çoklu mod kontrolü, servo/mikrofon/hoparlör açma-kapama ve FreeRTOS çekirdek yükü, RMT mikrosaniye verisi, göz sağlığı ile gece uyku grafiklerinin canlı izlenmesi.
* **Gelecek Akıllı Ev Genişleme Desteği:** İlerleyen aşamada MQTT, Matter veya Home Assistant entegrasyonu eklenerek evdeki akıllı lamba, priz, klima, perde ve TV gibi cihazların sesli ve sensör otomasyonuyla yönetildiği Alexa benzeri tam otonom akıllı ev merkezine dönüştürülebilmesi.

---

**Materyal ve Metod :**

**Kullanılan Materyal ve Malzeme:**
* **Mikrodenetleyici:** ESP32-S3-N16R8 Wi-Fi ve Bluetooth Geliştirme Kartı (Çift Çekirdek, 16 MB Flash, 8 MB OPI PSRAM)
* **Görüntü Birimi:** 2.8 inç SPI TFT LCD Ekran Modülü (ILI9341 / ST7789, 240×320 çözünürlük)
* **Ses Giriş ve Çıkış Modülleri:** INMP441 I2S Dijital Mikrofon Modülü, MAX98357A I2S 5V 3W Class-D Dijital Ses Yükseltici Amplifikatör Modülü, 3W Mini Hoparlör
* **Sensörler:** 2 adet HC-SR04 Ultrasonik Mesafe Sensörü, 1 adet HC-SR501 PIR Hareket Sensörü, 1 adet RCWL-0516 Mikrodalga Radar Modülü
* **Aktüatörler:** 2 adet Metal Dişli Mikro Servo Motor (MG90S — Yatay Pan & Dikey Tilt)
* **Güç ve Bağlantı Elemanları:** Doğrudan prizden beslenen 5V USB güç adaptörü, 35V 1000µF elektrolitik dekuplaj kondansatörü, HC-SR04 Echo 5V→3.3V direnç gerilim bölücüler ve doğrudan pin-to-pin bağlantı için jumper kablolar
* **Yazılım ve İnternet/Bulut Servisleri:** Arduino IDE / ESP32 Core (C++, FreeRTOS, Adafruit GFX/ST7789, LittleFS), Supabase Cloud (PostgreSQL, pgvector, Realtime WebSocket, Auth & RLS), Groq Cloud API (Whisper-Large-v3-Turbo STT & Qwen LLM), Google TTS, Python 3.12 (Windows PC Ajanı), Flutter (Android Mobil Uygulama), Telegram Bot API

**Yöntem (Metod):**
1. **Donanım Kurulumu ve Doğrudan Güç Kararlılığı:** Tüm sensör, ekran, ses ve servo modülleri doğrudan jumper kablolar ile ESP32-S3 GPIO pinlerine bağlanacak ve sistem doğrudan prizden alınan 5V USB adaptör gücüyle çalıştırılacaktır. Servo ve Wi-Fi akım darbelerinde ekran beyazlaması ile resetlenmeyi önlemek için besleme hattına paralel 35V 1000µF kondansatör eklenecek; HC-SR04 Echo hatları direnç gerilim bölücü ile 3.3V seviyesine uyarlanacaktır.
2. **Çift Çekirdekli FreeRTOS Gömülü Mimari:** ESP32-S3 üzerinde ağ ve bulut iletişimi (`CloudTask`) **Çekirdek 0**'a; akışkan TFT göz çizimi (`faceTask`), 10 ms periyotlu smooth-damp servo motor kontrolü (`servoTask`), donanımsal 1 MHz RMT ultrasonik ölçümü (`sonarTask`) ve ana döngü **Çekirdek 1**'e yerleştirilecektir. SPI hattı çoklu çekirdek çakışmalarını engellemek amacıyla `TftLock` mutex kilidiyle korunacaktır.
3. **İnternet ve Bulut Tabanlı Haberleşme Omurgası:** Cihaz bir web sunucusu olarak kurgulanmak yerine doğrudan internete bağlanan bulut tabanlı bir IoT istemcisi olarak çalışacaktır. Cihaz, mobil uygulama ve PC ajanı arasındaki çift yönlü veri akışı **Supabase Cloud (PostgreSQL + Realtime WebSocket)** üzerinden yürütülecek; aynı ağda bulundukları anlarda ek hızlandırma için yerel aktarım desteği de sağlanacaktır. Tüm kullanıcı verileri QR/PIN sahiplenme ve kullanıcı kimliği (`owner_id`) ile izole edilecektir.
4. **Ses İşleme, Hafıza ve Yapay Zeka Niyet Ayrıştırma:** INMP441 mikrofondan yakalanan ses gürültü filtresinin ardından Groq Whisper API üzerinden metne çevrilecektir. Bulut vektör hafızasından (`pgvector`) ilgili notlar bağlama eklenerek Groq LLM'e gönderilecek; yanıt içindeki PC görev, alarm, hatırlama, yüz ifadesi ve kafa hareketi etiketleri eşzamanlı olarak yürütülecektir.
5. **Güvenli Masaüstü Otomasyonu ve Mobil Telemetri:** Windows bilgisayarındaki Python tabanlı PC ajanı, bulut kuyruğundan gelen komutları `HMAC-SHA256` imza, `nonce` koruması ve `PathGuard` dizin kısıtlarıyla doğrulayarak yürütecek; PDF ve ekran özetlerini mobil uygulamaya, talep edilen görselleri Telegram botuna aktaracaktır. Mobil uygulama üzerinden 6 çalışma modu ve gerçek sensör grafikleri canlı izlenecektir.
6. **Test ve Doğrulama:** Sistem üzerinde sesli komut/PDF özetleme akışları, çift RMT sonar kalibrasyonu, 35 cm göz sağlığı uyarısı, Air-Gesture PowerPoint geçişleri, su/esneme bildirimleri ve uyku/bekçi sensör kayıtları gerçek çalışma senaryolarında test edilecektir.

---

**Somut Çıktıları :**
* Prizden doğrudan beslenen, tüm sensör, ekran, ses ve iki eksenli metal dişli servoların entegre çalıştığı el yapımı ESP32-S3 kişisel robot prototipi.
* İşlemci yükü olmadan çalışan 1 MHz donanımsal RMT çift ultrasonik ölçüm, göz sağlığı takibi ve temassız PowerPoint sunum (Air-Gesture) modülü.
* İnternet üzerinden bulut STT/LLM/TTS servisleriyle konuşan, robotik ses üreten ve TFT ekranda duygu, saat, alarm ile su damlası/esneme animasyonları gösteren gömülü yazılım.
* Supabase Cloud (PostgreSQL, `pgvector` vektör hafıza ve Realtime WebSocket) üzerinde çalışan çok kullanıcılı ve QR/PIN eşleşmeli bulut veri altyapısı.
* Sesli veya mobil komutlarla PDF bulup özetleyen, masaüstü simgelerini düzenleyen, Word/PDF dönüştüren, ekran OCR özetleyen ve Telegram gönderimi yapabilen Windows PC otomasyon ajanı.
* Çoklu mod kontrolü, canlı FreeRTOS/RMT sistem monitörü, göz sağlığı ve gece uyku analizi grafikleri ile anlık Push Bildirim desteği sunan Android mobil uygulaması.
* Devre bağlantı rehberi, proje tanıtım sunumu ve doğrulama test çıktıları.

---

**Sonuç :**
Tamamen kişisel günlük ihtiyaçlardan yola çıkılarak el işçiliğiyle geliştirilen bu proje; yalnızca internete bağlı sorulara sözlü yanıt veren bir hoparlör yerine, kullanıcı başka bir işle meşgulken görev devralabilen, notlar tutup hatırlatmalar yapan, ortam ve göz sağlığı takibiyle uyarı veren uçtan uca bir Siber-Fiziksel Kişisel Asistan ekosistemi sunmaktadır. Açık ve modüler yapısı sayesinde ilerleyen aşamalarda ev içi akıllı cihazlara bağlanarak Alexa benzeri tam otonom bir akıllı ev asistanına kolayca dönüştürülebilecektir.
