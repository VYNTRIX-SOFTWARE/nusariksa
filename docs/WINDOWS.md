# Instalasi evaluasi Windows

Paket EXE evaluasi mengemas aplikasi, Node.js, PostgreSQL 17, dan WinSW untuk instalasi lokal pada Windows x64. Tidak ada unduhan pada tahap pemasangan. Paket ini bukan rilis produksi; gunakan komputer atau VM uji terisolasi dengan data sintetis.

- Windows yang masih didukung, hak administrator, .NET Framework 4.6.2 atau lebih baru dan runtime Visual C++ yang kompatibel dengan paket PostgreSQL diperlukan. Ketersediaan runtime pada mesin bersih perlu diuji.
- Aplikasi mendengarkan loopback port 3000, PostgreSQL khusus NusaRiksa port 55432. Tidak membuka firewall atau mengubah PostgreSQL lain. Konflik port, layanan atau data instalasi sebelumnya membatalkan instalasi.
- Berkas program berada di Program Files\\NusaRiksa, database dan kunci di ProgramData\\NusaRiksa. Kedua layanan menggunakan identitas layanan Windows terpisah. Identitas installer mendapatkan akses sementara saat initdb menggunakan token terbatas; akses sementara dicabut sebelum layanan database dijalankan. installation-status.txt mencatat tahap instalasi tanpa kredensial. Database memiliki role pemilik untuk migrasi dan role aplikasi non-superuser.
- Setelah pemasangan, bootstrap administrator masih menggunakan PowerShell interaktif dengan hak administrator: jalankan script tools\\bootstrap.ps1 dari direktori program dengan parameter -Name "BPR Contoh" -Kind BPR -Email admin@example.test. Password diminta secara interaktif, tidak ada password default. Buka http://localhost:3000.
- Uninstall menghentikan dan menghapus layanan milik NusaRiksa, tetapi mempertahankan seluruh ProgramData. Instalasi ulang, upgrade dan pemulihan data belum didukung oleh installer ini. Jangan menghapus direktori untuk mengatasi konflik tanpa cadangan terverifikasi dan persetujuan.
- Mode jaringan, wizard administrator, pemeliharaan backup/restore, SBOM dan signing belum tersedia. Tidak ada perubahan pada batas penggunaan instrumen PADK.

## Membangun paket evaluasi

Gunakan Windows dengan Git, Inno Setup 6 dan akses jaringan saat build. Penuhi ketentuan lisensi compiler. Jalankan installer/windows/build.ps1 -EvaluationBuild dari checkout commit yang bersih. Build mengunci versi dan memverifikasi SHA-256 sebelum mengekstrak dependensi. Paket PostgreSQL tidak menyertakan pgAdmin; binary server, library, share, dan dokumen lisensi PostgreSQL lainnya dipertahankan. Build menolak layout arsip yang tidak dikenal, entry di luar direktori tujuan, komponen runtime yang hilang, dan path staging atau instalasi yang melebihi batas konservatif. Node.js memakai checksum publik penerbit, WinSW memakai digest release GitHub. Checksum PostgreSQL ZIP bersumber dari manifest Chocolatey, bukan pengesahan penerbit EDB. Paket hanya untuk evaluasi sampai provenance distribusi dan lisensi dependensi diselesaikan. Jangan menerbitkan paket sebagai rilis publik. Artefak CI menyertakan checksum dan source code sesuai commit. Build tidak diklaim bit-for-bit reproducible.

CI Windows menguji layanan, readiness, binding loopback, restart dan pemeliharaan data saat uninstall pada runner sementara. Ini bukan pengganti uji pada Windows bersih, uji autentikasi, penilaian keamanan atau UAT.
