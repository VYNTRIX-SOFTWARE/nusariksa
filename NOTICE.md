# Pemberitahuan hak cipta dan asal proyek

NusaRiksa adalah proyek perangkat lunak sumber terbuka yang diprakarsai oleh **VYNTRIX**. Repositori pengembangan yang diumumkan oleh proyek: https://github.com/VYNTRIX-SOFTWARE/nusariksa.

Hak cipta atas masing-masing kontribusi tetap berada pada pencipta atau pemegang hak yang sah sesuai hubungan hukum dan dokumen pengalihan yang berlaku. Keberadaan kode pada organisasi GitHub VYNTRIX **tidak dengan sendirinya membuktikan** pengalihan semua hak cipta kontribusi kepada satu badan hukum. Pemberitahuan hak cipta individual dan pihak ketiga yang sah tidak boleh dihapus dengan melanggar lisensi.

## Lisensi kode

Kode NusaRiksa tersedia di bawah **GNU Affero General Public License versi 3 saja** (`AGPL-3.0-only`). Salinan lisensi lengkap ada pada [LICENSE](LICENSE).

Penggunaan, perubahan, distribusi, dan penggunaan komersial diperbolehkan sesuai AGPL-3.0. Distribusi salinan dan perubahan, serta pengoperasian versi modifikasi melalui jaringan, dapat menimbulkan kewajiban pemberitahuan lisensi dan penyediaan kode sumber sebagaimana diatur oleh AGPL-3.0. Perubahan wajib diberi penanda sebagaimana disyaratkan lisensi.

Perangkat lunak disediakan **tanpa jaminan**, sesuai ketentuan dalam AGPL-3.0. NusaRiksa **bukan** perangkat lunak resmi atau produk yang disahkan OJK.

## Nama, merek, dan atribusi

Penyebutan VYNTRIX sebagai pemrakarsa tidak otomatis berarti VYNTRIX adalah pemegang tunggal seluruh hak cipta kontribusi. Nama dan logo VYNTRIX/NusaRiksa tidak otomatis memperoleh izin penggunaan untuk mengklaim afiliasi, sponsor, atau dukungan resmi melalui lisensi kode. Lihat [panduan merek dan identitas proyek](TRADEMARKS.md).

Penggunaan nama proyek secara faktual untuk menjelaskan asal kode, menyebut dependensi, membahas kompatibilitas, atau mematuhi kewajiban atribusi tetap diperbolehkan menurut ketentuan yang berlaku. Pengubahan identitas visual atau nama suatu *fork* tidak menghapus kewajiban mempertahankan pemberitahuan hak cipta dan lisensi yang diwajibkan AGPL.

Dokumen ini merupakan informasi mengenai proyek, **bukan lisensi tambahan** atau larangan komersialisasi di luar AGPL-3.0.

## Komponen QR lokal

`apps/web/assets/qrcode-generator.js` memuat QR Code Generator for JavaScript (Kazuhiko Arase), MIT, dari https://github.com/kazuhikoarase/qrcode-generator (`js/dist/qrcode.mjs`, Git blob `444522524987df3a4e37c2a5150dc5c8a052bd44`). Teks lisensi MIT dipertahankan di dalam berkas vendor. NusaRiksa menggunakan encoder lokal untuk aktivasi TOTP, tanpa CDN atau layanan QR eksternal.
