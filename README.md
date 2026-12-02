# WidgetKu

Pemakaian Claude Code, kesehatan Mac, dan kondisi server kamu biasanya tersebar di banyak tempat: terminal, Activity Monitor, halaman akun, sesi SSH. WidgetKu mengumpulkannya ke satu maskot pixel kecil yang melayang di pojok layar dan satu ikon di menu bar.

Gratis, open source (MIT), satu berkas Swift, dan dibangun tanpa Xcode.

## Kenapa WidgetKu

### Kuota Claude selalu kelihatan

Maskot menampilkan persen kuota 5 jam dan mingguan akun Claude kamu. Warnanya berubah dari hijau ke oranye lalu merah saat kuota menipis, jadi kamu tahu kapan harus berhemat sebelum terkena batas.

### Ringkasan pemakaian dalam satu klik

Klik maskot untuk membuka kartu ringkasan: biaya, jumlah respons, token input dan output, cache tulis dan baca, hit rate, komposisi biaya, dan rincian per model. Pilih Hari ini, 30 hari, atau Semua. Angkanya dihitung dari log Claude Code di Mac kamu sendiri. Kalau kamu memakai router lokal 9router atau OmniRoute, jumlah permintaan hari ini ikut tampil.

Kartu menutup sendiri setelah tidak disentuh, dan maskot bisa digeser ke mana saja.

### Kesehatan Mac di menu bar

Kecepatan unduh dan unggah selalu tampil di menu bar, dengan satuan KB, MB, atau GB yang menyesuaikan sendiri. Di sebelahnya ada ikon RAM yang menampilkan persen terpakai, tekanan memori, dan GB terpakai dari total (misalnya `83% Warning` di atas `14.3/17.2 GB`). Ikon dan teksnya hijau saat Normal, oranye saat Warning, dan merah saat Critical. Klik ikonnya untuk melihat CPU, RAM, disk, baterai, kualitas Wi-Fi, dan tombol tes kecepatan internet bawaan macOS.

RAM ditampilkan bersama tekanan memori (Normal, Warning, Critical) versi macOS. Persen RAM terpakai yang tinggi sering terlihat mengkhawatirkan padahal sistem masih santai. Warna bar RAM mengikuti tekanan memori, jadi hijau berarti memang aman.

### Pantau server lewat SSH (opsional)

Kalau kamu punya VPS (satu atau lebih), WidgetKu bisa membaca CPU, RAM, disk, load, lalu lintas jaringan, jumlah container Docker, ping, dan uptime lewat satu perintah SSH baca saja tiap 30 detik. Bagian ini hanya muncul kalau kamu mengaturnya.

## Kebutuhan

- macOS 14 Sonoma atau lebih baru
- Command Line Tools (`xcode-select --install`)
- Claude Code yang sudah login, untuk angka kuota dan pemakaian

## Pasang

```bash
git clone https://github.com/dreinst/widgetku.git
cd widgetku
./build.sh
```

Skrip ini mengompilasi `~/Applications/UsageWidget.app` dan memasang LaunchAgent supaya WidgetKu menyala setiap login. Jalankan lagi `./build.sh` setiap kali kamu mengubah kode.

### Mengatur VPS

```bash
defaults write com.dreinst.usage-widget vpsHosts -array "utama=user@server-1" "cadangan=user@server-2"
```

Tiap entri berformat `nama=user@alamat`, dan namanya jadi judul bagian di panel menu bar (misalnya VPS UTAMA). Semua server dibaca bersamaan. Pastikan `ssh user@alamat` sudah bisa masuk tanpa kata sandi (pakai kunci SSH), lalu jalankan ulang `./build.sh`. Untuk menghapusnya: `defaults delete com.dreinst.usage-widget vpsHosts`.

Pengaturan lama `vpsHost` (satu server tanpa nama) masih dibaca selama `vpsHosts` belum diisi.

### Pintasan

| Aksi | Cara |
| --- | --- |
| Sembunyikan atau tampilkan maskot | Option+U atau Cmd+H |
| Buka ringkasan | Klik maskot |
| Buka Claude Code di Terminal | Tombol `claude` di ringkasan |
| Matikan WidgetKu | `launchctl bootout gui/$(id -u)/com.dreinst.usage-widget` |

## Privasi

WidgetKu tidak punya server dan tidak memakai analitik. Log Claude Code dibaca langsung dari `~/.claude`, dan hasil hitungannya disimpan di `~/Library/Application Support/UsageWidget`. Koneksi keluarnya hanya tiga:

- `api.anthropic.com` untuk angka kuota, memakai token login Claude Code yang sudah ada di Keychain (tiap 5 menit)
- server VPS kamu lewat SSH, hanya kalau `vpsHosts` diatur
- tes kecepatan `networkQuality` bawaan macOS, hanya saat tombolnya ditekan

## Lisensi

MIT. Lihat [LICENSE](LICENSE).
