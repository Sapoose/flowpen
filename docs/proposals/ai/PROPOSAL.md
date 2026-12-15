# FlowPen — AI akışı önerileri

*Kapsam:* seçim → hızlı eylem tepsisi → cevap okuma → devam konuşması → geçmiş → çalışma. *Durum:* öneri, kod değişikliği yok.
*Kaynaklar:* `docs/DESIGN.md` (Study Paper), `docs/screens/29–34`, `docs/design-review/answer-*.png`, `App/Sources/AI/*`.

Mockup'lar iPad 11" (834×1194 dikey, 1194×834 yatay), DESIGN.md token'larıyla çizildi. SF Pro yerine Inter, SF Mono yerine JetBrains Mono, öğrenci mürekkebi için Caveat kullanıldı. Görsellerdeki siyah numaralı daireler (①②…) aşağıdaki maddelere bağlanan tasarım notlarıdır, arayüzün parçası değildir.

| PNG | İçerik |
|---|---|
| `01-selection-tray.png` | Serbest halka seçimi, bölge algılama, "Okuduğum" satırı, bağlama göre sıralanmış eylemler |
| `02-check-and-guide.png` | "Çözümümü kontrol et" satır satır karar + adım adım rehberlik, gizli cevap, etiketli eylemler |
| `03-landscape-thread.png` | Yatay panel: sayfa ↔ adım bağı, adıma bağlı devam sorusu, sayfaya eklenen AI notu, alıntıyla sorma |
| `04-draw-reply.png` | Bağlamlı "Kendin yaz" tuvali, canlı okuma önizlemesi |
| `05-study-review.png` | "Çalışma" sayfası: tekrar kartları, takıldığın adımlar, mini test |
| `06-states-trust.png` | Halka/karalama, çevrimdışı kuyruk, "Kontrol et", ikinci görüş, kota, kopan akış, düşünme durumu |

---

## Bugünkü durum (kısa denetim)

Ekran görüntülerinde gördüğüm ve önerilerin temelini oluşturan sorunlar:

1. **Seçim bir dikdörtgene dönüşüyor** (`30-chips`): öğrencinin çizdiği halka kayboluyor. Kutu başlığın üstündeki boş alanı da içine alıyor. AI'nin neyi "gördüğü" de belli değil.
2. **Tepside 8 eylemin hepsi aynı ağırlıkta.** Seçimin içeriği ne olursa olsun (kapak sayfası, soru, öğrencinin kendi çözümü) aynı sırayla geliyor. "Adım adım" her zaman varsayılan, yani tepsi önce cevabı vermeye yöneltiyor.
3. **Cevap bir sohbet metni gibi akıyor.** Adımlar düzgün ama öğrencinin denemesine bir yer yok, "CEVAP" kutusu hep açık. `answer-panel-light.png`'de "YOU ASKED" bloğu iki kez basılmış (render hatası). `MIN (2, 0)` etiketi eğrinin üstüne biniyor.
4. **Eylem satırında etiketsiz ikonlar var** (hoparlör, kopyala, çiz). "Daha güçlü çöz" eski cevabı **siliyor** (`AIController.strongerSolve()` son asistan mesajını `removeLast()` ile atıyor), yani iki cevabı karşılaştırmak mümkün değil.
5. **Önerilen sorularda iki farklı stil var** (✦ ikonlu cobalt çerçeveli ve düz metin). ✦ ikonu tam olarak "AI slop" görünümü. DESIGN.md de "no icons" diyor.
6. **Çizerek yanıtta bağlam yok** (`31b`): boş beyaz alan, hangi soruya cevap verildiği görünmüyor. Altta ikinci bir "Ask a follow-up" alanı da var.
7. **Geçmiş yalnızca bir liste** (`34`): yüzen kartın üstüne açılıyor, kart arkada yarım görünüyor. Çalışmaya dönük hiçbir şey sunmuyor (hata, tekrar, durum).
8. **Kart modunda gövde boş kalıyor** (`32`: başlık ve eylemler var, metin yok). Sheet başlığındaki kırpma küçük resmi boş (`31`).

---

## Öneriler (etkiye göre sıralı)

### 1. "Çözümümü kontrol et"i satır satır karara dönüştür — en yüksek etki
**Görsel:** `02-check-and-guide.png` ①②

- **Sorun:** FlowPen'in asıl farkı, öğrencinin el yazısı çözümünü PDF sorusuyla birlikte görebilmesi. Bugünkü "Check my work" ise düz paragraf dönüyor. Öğrenci hangi satırının yanlış olduğunu metinden kendisi çıkarmak zorunda kalıyor.
- **Öneri:** Cevap "SENİN SATIRLARIN / YOUR LINES" bloğuyla açılsın. Her satır için öğrencinin **kendi mürekkebinin kırpıntısı** (S1, S2, S3) + durum işareti (✓ `success`, – `warning`, ✕ `danger`) + tek cümlelik gerekçe gösterilsin. Başlık sonucu söylesin: "Neredeyse tamam — bir adım eksik / Almost — one step missing". Sayfada da aynı satırların yanına küçük cobalt pinler düşsün (`1 ✓`, `2 ✓`, `3 ↳`). Pine dokunmak cevabı ilgili satıra kaydırsın.
- **Neden:** Hata yerini bulmak, öğrenmenin en değerli anı. Mürekkebin kendisini göstermek AI'nin doğru okuduğunu da kanıtlar (güven). Aynı yapı ileride "Takıldıklarım" listesini besler (#5).
- **Efor:** M (prompt'ta yapılandırılmış ` ```lines ` bloğu, satır bbox'larının kırpılması, yeni bir renderer bileşeni). **Risk:** el yazısı satır bölmesi hatalı olabilir. Bölme başarısızsa düz paragrafa düşülür. Model satır uydurmasın diye her satıra bbox referansı zorunlu tutulur.

### 2. Önce dene, sonra gör: rehberli adımlar + gizli cevap
**Görsel:** `02-check-and-guide.png` ③, `01-selection-tray.png` (anahtar)

- **Sorun:** Bugün varsayılan eylem "Adım adım" ve cevap tek seferde tamamen açılıyor. Bu ödev kopyalamaya davet ediyor. Öğretmenler ve veliler için de güvensiz bir izlenim yaratıyor.
- **Öneri:** Tepsiye **"Cevabı hemen gösterme / Don't reveal right away"** anahtarı eklensin (ayarda varsayılanı seçilebilir). Açıkken adımlar tek tek açılır. Etkin adımda üç düğme olur: **"Kendim yazayım / I'll write it"** (#7 tuvalini açar), **"Küçük ipucu / Small hint"**, **"Göster / Show"**. Sonraki adımlar soluk görünür ve "01'DEN SONRA AÇILIR / UNLOCKS AFTER 01" etiketini taşır. "CEVAP / ANSWER" kutusu kesikli çerçeveyle "Gizli — önce kendin bitir / Hidden — finish first" olarak durur, tek dokunuşla açılır. Kilit sıkı değil, öğrenci her zaman açabilir.
- **Neden:** Retrieval practice ve kademeli ipucu, çalışma uygulamasında en büyük öğrenme farkını yaratır. Ürünü "cevap makinesi"nden "masa başı öğretmen"e taşır.
- **Efor:** M. **Risk:** Hızlı cevap isteyen öğrenciyi yavaşlatabilir. Bu yüzden anahtar görünür olmalı ve son tercih hatırlanmalı.

### 3. Seçimi koru, ne gördüğünü söyle: halka, karalama ve "Okuduğum" satırı
**Görsel:** `01-selection-tray.png` ①②, `06-states-trust.png` A

- **Sorun:** Halka dikdörtgene dönüşüyor (`outline` zaten kaydediliyor ama gösterilmiyor). Karalama ile halka arasındaki fark ekranda görünmüyor. Öğrenci AI'nin soruyu yanlış okuduğunu ancak cevabın ortasında fark ediyor.
- **Öneri:**
  - Halka seçim, öğrencinin çizdiği **serbest kesikli halka** olarak kalsın (bbox değil). Damga: "SEÇİM / SELECTION".
  - **Karalama** metin seçer: altındaki kelimeler cobalt @16% fosforlu bantla vurgulanır, damga "SATIR · “kritik nokta” / LINE" olur ve metin tepside alıntı olarak görünür. Eylemler de değişir: "Anlamı / Meaning", "Tanım / Definition", "Örnek ver / Example".
  - Algılanan bölgeler halkanın içinde küçük etiketlerle işaretlensin: "SORU / QUESTION", "SENİN ÇÖZÜMÜN · 3 SATIR / YOUR WORK · 3 LINES".
  - Tepsinin en üstünde **"OKUDUĞUM / I READ"** satırı yer alsın: soru KaTeX ile bir satırda + "Düzelt / Fix" düğmesi. Hızlı bir Haiku/on-device OCR çağrısıyla, eylem seçilmeden gelir.
- **Neden:** Yanlış okuma, "AI saçmaladı" hissinin bir numaralı kaynağı. 1 saniyelik bir doğrulama tam cevabı ve kotayı boşa harcamaktan iyidir. Halkanın korunması "kalemle çalışıyorum" hissini de güçlendirir.
- **Efor:** M. **Risk:** "Okuduğum" ek bir çağrı demek (maliyet, gecikme). Gecikmeli gösterilebilir ve tepsinin kullanımını bloklamamalıdır.

### 4. Bağlama göre sıralanan, üç ana eylemli tepsi
**Görsel:** `01-selection-tray.png`

- **Sorun:** Sekiz eşit chip karar yükü yaratıyor. Kapak sayfası seçildiğinde bile "Step-by-step" öneriliyor (`30-chips`).
- **Öneri:** Üç büyük birincil eylem (44 pt) olsun, birincisi cobalt dolgulu. Sıra seçime göre belirlensin:
  - soru + öğrenci mürekkebi → **Çözümümü kontrol et**, Sadece ipucu, Adım adım
  - yalnızca soru → İpucu, Adım adım, Benzer soru
  - metin/tanım → Basitçe anlat, Özetle, Örnek ver
  - yabancı dil → Çeviri / anlamı
  
  Kalan eylemler altta noktalı ayırıcılı düz metin satırında durur. Başlık cümlesi bağlamı söyler: "Soruyu ve **senin çözümünü** görüyorum. Ne yapayım? / I can see the question and your work." Başlığın sağında model + kalan hak: "SONNET · OTOMATİK | 38 HAK".
- **Neden:** Hız ve odak. Doğru eylem bir dokunuşla seçilir, "AI her şeyi yapar" kalabalığı ortadan kalkar.
- **Efor:** S–M (sınıflandırma #3'teki ön okumadan gelir). **Risk:** Yanlış sınıflandırma. Ancak bütün eylemler her zaman tek satır uzaklıkta durur.

### 5. "Çalışma" sayfası: Takıldıklarım + Tekrar kartları + mini test
**Görsel:** `05-study-review.png`

- **Sorun:** AI konuşmaları geçmişte kayboluyor. Öğrenci aynı hatayı bir hafta sonra yeniden yapıyor.
- **Öneri:** Geçmiş sheet'i **"Çalışma / Study"** olarak yeniden tasarlansın. Üç sekme olsun: "Sorular / Questions" (bugünkü liste), "Takıldıklarım / Stuck" (#1'deki – ve ✕ satırları, "Takıldım" basılan adımlar, kategori filtresiyle: "Eksik gerekçe / Missing reasoning", "İşlem hatası / Calculation error"), "Tekrar / Review".
  - **Kart:** ön yüzde AI'nin yazdığı kavram sorusu + **öğrencinin o gün yazdığı mürekkep satırı**. Arka yüzde kaynak adım + formül bloğu. Dört derecelendirme düğmesi zamanlamayı açıkça gösterir: "Bilemedim 10 dk / Zorlandım 1 gün / Bildim 3 gün / Çok kolay 1 hafta" (basit SM-2).
  - "Kart yap / Make card" düğmesi her cevapta (#6), her takılma satırında ve önerilerde bulunur.
  - **"Kendini sına / Quiz me":** takıldığın adımlardan 5 soruluk mini test. Cevaplar tuvalde yazılır (#7) ve #1 akışıyla kontrol edilir.
  - Kütüphanedeki defter kapağında bugünkü kart sayısı küçük bir rozetle gösterilir.
- **Neden:** Uygulamanın her gün açılma sebebini AI üretir, ama tekrar bilimsel temelli yapılır. Rakip not uygulamalarında bu "kendi hatandan kart" döngüsü yok.
- **Efor:** L (veri modeli: `AIThread`'e `cards`, `verdicts`; zamanlayıcı; yeni ekran). **Risk:** Kapsam büyük. Önce "Takıldıklarım" + elle "Kart yap" (M) yapılabilir, otomatik kartlar ve test sonra gelir.

### 6. Cevaptan sayfaya: "Sayfaya not" ve adım ↔ sayfa bağı
**Görsel:** `03-landscape-thread.png` ①②, `02` alt eylem satırı

- **Sorun:** Cevap panelde kalıyor, sayfaya geçmiyor. Öğrenci aynı şeyi elle kopyalıyor ya da sınava çalışırken notu bulamıyor.
- **Öneri:**
  - Her adım ve "CEVAP" kutusu **sürüklenebilir**: uzun basıp sayfaya bırakınca kâğıt renginde bir **"AI NOTU / AI NOTE"** fişi oluşur. Fişte cobalt damga, kaynak etiketi ("ADIM 03 · İKİNCİ TÜREV TESTİ"), dizilmiş formül ve tutamak bulunur. Eylem satırındaki "Sayfaya not / Add to page" düğmesi de aynı fişi seçimin altına yerleştirir.
  - Fiş taşınabilir ve silinebilir. Dışa aktarmada isteğe bağlıdır ("AI notlarını dahil et"). Dokunulunca konuşma açılır.
  - **Bağ:** panelde bir adıma dokunulduğunda (yatayda üzerine gelindiğinde) sayfada ilgili satır cobalt çerçeveyle vurgulanır ve "ADIM 03" damgası çıkar. Tersine, sayfadaki pine dokunmak panelde adımı açar.
- **Neden:** Not defterinin "tek kaynak" olması. Bilgi öğrencinin kendi sayfasında, kendi mürekkebinin yanında kalır.
- **Efor:** M–L (sayfa annotation katmanı zaten var; fiş türü + dışa aktarma bayrağı eklenir). **Risk:** Sayfa kalabalığı. Fişler varsayılan olarak tek satıra katlanır ve "AI notlarını gizle" anahtarı sunulur.

### 7. Bağlamlı "Kendin yaz" tuvali ve canlı okuma
**Görsel:** `04-draw-reply.png`

- **Sorun:** `31b`'de boş bir beyaz alan, küçük bir yönerge ve iki giriş alanı var. Neye cevap yazıldığı belli değil, AI'nin ne okuyacağı da.
- **Öneri:** Başlık "Kendin yaz / Write it yourself" olsun, eyebrow'da hangi adım olduğu yazsın ("EKSİK ADIM 1 / 2"). Üstte **adım bandı** yer alsın: "01 · İkinci türevi bul. f'(x)=3x²−6x → f''(x)=?" + "İpucu". Tuval `solutionPaper` + 24 pt nokta ızgara. Mini araç çubuğunda kalem, silgi, 3 renk ve geri al bulunur. Sağ üstte **"OKUDUĞUM"** önizlemesi (on-device el yazısı tanıma) KaTeX ile gösterilir. Alt bar: "İptal", "Takıldım / I'm stuck", birincil "Gönder ve kontrol et / Send & check". Takip giriş alanı bu modda gizlenir. "Sayfaya da kopyala" seçeneği mürekkebi sayfadaki çözüm alanına taşır.
- **Neden:** Rehberli adımların (#2) doğal tamamlayıcısı. Kalem uygulamasında cevabı yazmak, klavyeden daha doğal.
- **Efor:** S–M. **Risk:** On-device tanıma matematikte zayıf kalabilir. Önizleme yalnızca bilgilendirme amaçlıdır, gönderim yine görüntüyle yapılır.

### 8. Konuşma tasarımı: adıma bağlı sorular, alıntı, sade öneriler
**Görsel:** `03-landscape-thread.png` ③–⑥

- **Sorun:** Takip cevapları uzun bir metin akışına ekleniyor. Önceki cevap kaydırma içinde kayboluyor. "YOU ASKED" bloğu tekrar ediyor. Önerilerde ✦ ikonları ve iki farklı stil var.
- **Öneri:**
  - Takip sorusu geldiğinde ilk cevap **"İLK CEVAP · 4 ADIM"** özet kartına katlanır (adım başlıkları + CEVAP satırı + "Aç"). Öğrenci her zaman yerini bilir.
  - Öğrenci mesajı `bg` zeminli, 1 pt çerçeveli bir blok olur ("SEN · 21:04"). Bir adıma bağlıysa içinde 2 pt mürekkep çizgili bir alıntı satırı bulunur ("03 · İkinci türev testi").
  - AI cevabının başında "AI · OPUS · 21:04" damgası yer alır. Model değişimi her turda görünür.
  - **Alıntıyla sor:** cevaptaki bir kelime grubu seçilince giriş alanının üstüne alıntı şeridi yapışır (“yukarı bükey” — alıntı ×). `pendingQuote` zaten var, yalnızca görsel karşılığı eksik.
  - **Öneriler:** "SIRADAKİ / NEXT" eyebrow'u + en fazla 3 sade chip (ikonsuz, tek stil). Model önerilerinin yanında sabit pedagojik niyetler bulunur: "Neden?", "Benzer soru ver", "Beni test et", "Kart yap".
- **Neden:** Uzun konuşmalar okunabilir kalır. Sohbet botu görünümünden çalışma defteri görünümüne geçilir.
- **Efor:** S–M. **Risk:** Düşük.

### 9. Güven sinyalleri: "Kontrol et", ikinci görüş, gerçek ilerleme
**Görsel:** `06-states-trust.png` C, D, G; `02` alt bilgi satırı

- **Sorun:** Model etiketi var, ama cevabın hangi kısmına güvenileceğini söyleyen bir şey yok. "Stronger solve" eski cevabı siliyor. Düşünme durumu genel metinler döndürüyor ("Reading… Thinking…").
- **Öneri:**
  - **"KONTROL ET / CHECK THIS":** model düşük güvenli bir okuma ya da adım işaretlerse (yapılandırılmış `uncertain` alanı), ilgili ifade noktalı cobalt alt çizgiyle gösterilir ve hemen altında "Bunu doğru mu okudum? Evet / Hayır, 3x³" sorusu çıkar. Genel "AI hata yapabilir" uyarısı yerine nokta atışı bir uyarı.
  - **"İkinci görüş · Opus / Second opinion":** "Daha güçlü çöz" yeni bir cevap ekler. Başlıkta "Sonnet | Opus" segmenti yer alır, üstte bir karar bandı bulunur: "Aynı sonuç ✓" ya da "Farklı: adım 03" + "Farkları göster".
  - **Düşünme durumu:** gerçek aşamalar gösterilir: "Soruyu okudum ✓ — 3 satırını okudum ✓ — Satır 3'ü kontrol ediyorum…" (aşamalar istemci tarafında bilinir: görüntü yükleme, OCR ön okuma, ilk token).
  - Cevap altında küçük bir köken satırı: "Satırların el yazından okundu. Yanlış okuduğum bir şey varsa satıra dokun."
- **Neden:** Öğrenci (ve veli) neye güveneceğini bilir. İki modelin uyuşması, "emin olmak" için Opus'a gitmeyi anlamlı kılar.
- **Efor:** M. **Risk:** Model güven skorunun kalibrasyonu zayıf olabilir. Bu yüzden yalnızca OCR belirsizliği ve iki model uyuşmazlığı gibi somut sinyallerle başlanmalı.

### 10. Hata, çevrimdışı ve kota: çalışmayı asla durdurma
**Görsel:** `06-states-trust.png` B, E, F

- **Sorun:** Çevrimdışıyken AI araçları %50 opaklıkta ve sallanıyor, yani soru kayboluyor. Akış koptuğunda "Tekrar dene" baştan başlatıyor. Kota dolduğunda çalışma ekranı duvara çarpıyor.
- **Öneri:**
  - **Çevrimdışı kuyruk:** seçim ve eylem yerel olarak saklanır. Sayfada soluk kesikli halka + "SIRADA · ADIM ADIM" damgası görünür, banner'da "2 BEKLİYOR" yazar. Bağlantı gelince cevaplanır ve bildirim gelir.
  - **Kopan akış:** yarım metin %60 opaklıkta korunur, "Bağlantı 03. adımda koptu" mesajı çıkar, "Kaldığı yerden sürdür / Resume" (birincil) ve "Baştan" düğmeleri sunulur. Yeniden deneme kotadan düşmez.
  - **Kota:** tepsi başlığında hep görünür "38 HAK", %90'da `warning` çubuğu. Dolduğunda başlık "Bugünlük yeni soru hakkın bitti" olur. Eski cevaplar, kartlar ve tekrar her zaman açık kalır ("Kartlara git" ikinci düğme), açık bir konuşmadaki takip soruları için küçük bir tampon bırakılabilir.
- **Neden:** Sınav gecesi, metroda, yurtta çevrimdışı olmak normal. Kota anı, kullanıcının en çok sinirlendiği an.
- **Efor:** S–M. **Risk:** Kuyruk birikimi kotayı aşabilir. Kuyruk kalan hakla sınırlanmalı.

### 11. Yatay ve dikey: düzen kuralları
**Görsel:** `03` (yatay), `01/02/04` (dikey)

- **Sorun:** Geçmiş paneli yüzen kartın üstüne açılıyor (`34`). Kart seçimi örtebiliyor (`33`). Kart modunda gövde boş kalabiliyor (`32`).
- **Öneri:**
  - **Dikey:** varsayılan sheet. Açılınca sayfa kaydırılır ve seçim + öğrenci satırları sheet'in üstünde görünür kalır (`02`'deki gibi sayfa pinleri görünür). Rehberli adımlarda sheet orta detent'te (~%55) açılır.
  - **Yatay:** panel + canvas yeniden ortalanır. Panelde adım ↔ sayfa vurgusu (#6) hover ile çalışır (Pencil hover / pointer).
  - Çalışma/Geçmiş paneli açıkken yüzen kart otomatik olarak panele **yerleşir** (üst üste iki yüzey olmaz).
  - Kart modunda en az 120 pt gövde yüksekliği garanti edilir, aksi halde sheet'e geçilir.
- **Efor:** S. **Risk:** Düşük.

### 12. Hızlı düzeltmeler (cilalama)
- Tekrarlanan "YOU ASKED" bloğu (`answer-panel-light.png`).
- Grafik etiketleri eğriyle çakışmasın: etiket kutusu + çarpışma kaçınma, gerekirse ekseni aşağı taşıma.
- Eylem satırında **etiketli** düğmeler: "Sayfaya not", "Tekrar kartı", "Dinle", ikon-only olarak yalnızca kopyala.
- Sheet başlığındaki kırpma küçük resmi boş kalmasın (`31`). Dosya gecikirse sayfa render'ından üretilsin.
- Önerilerde ✦ ikonu kaldırılsın, tek chip stili kullanılsın (DESIGN.md §9.4 ile uyumlu).
- "Check with code" adımı (Python) öğrenci için ancak programlama derslerinde gösterilsin.
- **Efor:** S. **Risk:** Yok.

---

## Önerilen sıra

1. **Sprint 1 (S):** #12 hızlı düzeltmeler, #11 düzen, #8 konuşma tasarımı, #10'dan "kaldığı yerden sürdür".
2. **Sprint 2 (M):** #3 halka/karalama + "Okuduğum", #4 bağlamsal tepsi, #9'dan ikinci görüş (yeni cevap ekle, silme).
3. **Sprint 3 (M):** #1 satır satır kontrol, #2 rehberli adımlar, #7 bağlamlı tuval.
4. **Sprint 4 (L):** #6 sayfaya not, #5 Çalışma sayfası (önce Takıldıklarım + elle kart, sonra zamanlayıcı ve mini test).

## Tasarım kuralları (bütün öneriler için)
- Cobalt yalnızca AI anlamına gelir. Doğru/eksik/hata için `success`/`warning`/`danger` kullanılır. Öğrenci mürekkebi her zaman öğrencinin rengidir.
- Spinner, gradyan ve ✦ "sihir" ikonu yok. Durum metni gerçek ilerlemeyi anlatır.
- Her AI çıktısında **kaynak** gösterilir: hangi sayfa, hangi satır, hangi model.
- Öğrencinin kendi mürekkebi arayüzde birinci sınıf içerik olarak yer alır (kontrol satırları, kartlar, tuval).
