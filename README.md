<div align="center">

<img src="docs/icon.png" alt="" width="112">

# Mac Cooler

Mac'ini neyin yavaşlattığını ve diskini neyin doldurduğunu gösterir.<br>SwiftUI ile yazıldı, dış bağımlılığı yok, internete bağlanmaz.

![macOS 26+](https://img.shields.io/badge/macOS-26%2B-257DE0) ![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F47230) [![MIT](https://img.shields.io/badge/lisans-MIT-00B894)](LICENSE)

**Türkçe** · [English](README.en.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/tr/overview-dark.png">
  <img src="docs/tr/overview-light.png" alt="Genel Bakış ekranı" width="820">
</picture>

</div>

## Neler yapar

<table>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/tr/memory-dark.png">
  <img src="docs/tr/memory-light.png" alt="Bellek" width="100%">
</picture>

**Bellek**<br>En çok bellek kullananları listeler. <code>node</code> gibi arka plan süreçlerinin komutunu ve klasörünü gösterir, istediğini kapatırsın.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/tr/cleanup-dark.png">
  <img src="docs/tr/cleanup-light.png" alt="Temizlik" width="100%">
</picture>

**Temizlik**<br>Önbellek, eski günlük, derleme çıktısı ve eski araç sürümlerini bulur. Neyin gideceğini sen seçersin.

</td>
</tr>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/tr/map-dark.png">
  <img src="docs/tr/map-light.png" alt="Disk Haritası" width="100%">
</picture>

**Disk Haritası**<br>Klasörleri kapladıkları yere göre kutular halinde çizer. Yalnızca okur.

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/tr/system-dark.png">
  <img src="docs/tr/system-light.png" alt="Sistem Alanı" width="100%">
</picture>

**Sistem Alanı**<br>Dolu alanın dökümünü çıkarır. Okuyamadığı kısmı gizlemez, ayrı satırda gösterir.

</td>
</tr>
</table>

**Pil** sayfası sağlık, döngü ve sıcaklığı gösterir. **Otomatik** sayfası düzenli temizlik ve uyarıları ayarlar; hepsi sen açana kadar kapalıdır. Menü çubuğunda küçük bir özet durur.

<sub>Görüntülerdeki veriler uydurmadır.</sub>

## Kurulum

macOS 26 ve Swift 6.2 (Xcode 26) gerekir. Hazır indirme yok, kaynaktan derlenir:

```sh
git clone https://github.com/ahmetulkr/maccooler.git
cd maccooler
./scripts/build-app.sh
open "dist/Mac Cooler.app"
```

Oturum açılışında başlaması için uygulamayı `/Applications` klasörüne taşı.

**Tam Disk Erişimi** isteğe bağlıdır. Verirsen Çöp Kutusu ve korumalı klasörler de ölçülebilir: Sistem Ayarları > Gizlilik ve Güvenlik > Tam Disk Erişimi. Uygulama ad hoc imzalı olduğu için yeniden derleyince izni tekrar vermen gerekebilir.

## Diller

Türkçe, İngilizce, Almanca, Fransızca ve İspanyolca. Uygulama macOS'in dilini izler. Yalnızca Mac Cooler'ın dilini değiştirmek için: Sistem Ayarları > Genel > Dil ve Bölge > Uygulamalar.

Yeni dil eklemek için `Localization/en.lproj` klasörünü kopyala, değerleri çevir ve pull request aç. Düzeltmeler de makbule geçer.

## Güvenlik kuralları

**Silme**
- Yalnızca `CleanupPolicy` içindeki izin listesine uyan yollar silinir. Kural taramada ve silmeden hemen önce iki kez uygulanır.
- Sembolik bağlantılar, başka kullanıcıya ait dosyalar, `com.apple.*` önbellekleri ve sistem birimleri kapsam dışıdır.
- Çalışan bir sürecin kullandığı öğeler atlanır.
- Önbellek, eski günlük ve Çöp Kutusu içeriği **kalıcı silinir**. Diğer her şey Çöp Kutusu'na taşınır.

**Süreç kapatma**
- macOS'in arka plan süreçleri Sistem altında toplanır ve kapatılamaz.
- Pencereli uygulamalara normal çıkış isteği gider, kaydedilmemiş işi sorabilirler. Arka plan süreçleri sormadan kapanır.
- Kapatmadan önce PID'nin hâlâ aynı sürece ait olduğu doğrulanır.

**RAM "boşaltma" düğmesi neden yok?** `purge` yalnızca disk önbelleğini atar, uygulamaların tuttuğu belleği geri vermez.

## Geliştirme

```sh
swift test                  # testler
./scripts/screenshots.sh    # docs/ görüntüleri, ekran kaydı izni ister
```

| Klasör | İçerik |
|---|---|
| `Sources/MacCoolerCore` | Ölçüm, temizlik kuralları, süreçler |
| `Sources/MacCooler` | SwiftUI arayüzü |
| `Localization` | Çeviriler |
| `Tests` | Çekirdek testleri |

Hata bildirimi ve katkılar için [Issues](https://github.com/ahmetulkr/maccooler/issues) ve pull request açık. Silme kurallarını değiştiren katkılara test ekle.

## Lisans

[MIT](LICENSE)
