# Política de privacidad

Fecha: 8 de diciembre de 2026 · Versión 2

**Responsable:** Felix Baumann, [DIRECCIÓN], [CORREO ELECTRÓNICO]

## En resumen
- Sin cuenta, sin seguimiento, sin publicidad y sin servicios de análisis.
- El proveedor no tiene servidores propios. La pantalla, las entradas, el portapapeles y los archivos viajan cifrados directamente entre tus dispositivos.
- Para conectarse por internet, las apps usan Apple iCloud. Algunos identificadores técnicos se guardan en una base de datos que el proveedor puede consultar; el nombre de tu Mac no se puede leer allí (apartado 3).

## 1. Datos en tus dispositivos
Estos datos permanecen en tus dispositivos; el proveedor no tiene acceso a ellos:
- **Vinculaciones:** nombre, ID de dispositivo y clave pública de los dispositivos vinculados; la clave privada propia se guarda en el llavero.
- **Registro de seguridad (Mac):** sesiones, vinculaciones e intentos rechazados con fecha y nombre del dispositivo, como máximo 200 entradas.
- **Archivos recibidos** en la carpeta «MacRemote» y los **ajustes** de las apps.
- **Secreto del autenticador (Mac)** en el llavero, si configuras un autenticador.

## 2. Durante una sesión
El contenido de la pantalla, las entradas de ratón y teclado, el portapapeles (si lo sincronizas) y los archivos que transfieres viajan mediante WebRTC directamente entre el iPad o iPhone y el Mac. La conexión está cifrada de extremo a extremo (DTLS/SRTP). El proveedor no puede ver este contenido.

**Búsqueda de dirección (STUN):** para que los dispositivos se encuentren entre redes distintas, las apps consultan servidores STUN de Google (Google LLC, EE. UU.) y Cloudflare (Cloudflare, Inc., EE. UU.) para conocer la dirección pública. Estos servidores reciben la dirección IP y el puerto de tu dispositivo, pero ningún contenido.

**Relé (opcional):** si configuras en el Mac tu propia cuenta de Cloudflare como relé, las conexiones que no se pueden establecer directamente pasan por Cloudflare. El contenido sigue cifrado; Cloudflare ve direcciones IP, horas y volúmenes de datos. En ese caso, la relación contractual es entre tú y Cloudflare.

## 3. Conexión a través de iCloud
Para conexiones fuera de tu propia red Wi-Fi, las apps usan la base de datos pública de la app en Apple iCloud (CloudKit). En ella se guardan:
- **El anuncio del Mac:** ID de MacRemote, ID de dispositivo, clave pública y la última hora en que estuvo accesible. Estos datos no están cifrados para que un dispositivo pueda encontrar el Mac por su ID. Se conservan mientras se use MacRemote Host. Un dispositivo solo conoce el nombre de tu Mac después de introducir el código correcto, de forma cifrada.
- **Solicitudes de vinculación y mensajes de conexión:** cifrados de extremo a extremo; se eliminan tras unos cinco minutos.

Apple trata estos datos como proveedor de servicios. El proveedor puede consultar técnicamente la base de datos pública (identificadores, horas; no el contenido cifrado) y solo lo hace para resolver errores o en caso de abuso.

A través del servicio de notificaciones push de Apple, iCloud activa la app cuando llega un mensaje nuevo; para ello, Apple trata un token del dispositivo.

## 4. Apple y el App Store
La política de privacidad de Apple se aplica a la descarga, las actualizaciones y, si lo has permitido, los informes de fallos. El proveedor recibe los informes de fallos de Apple sin tu nombre.

## 5. Bases jurídicas
- Art. 6.1.b RGPD: tratamiento necesario para que el control remoto funcione tal como lo usas.
- Art. 6.1.f RGPD: búsqueda de dirección mediante STUN, prevención de abusos y resolución de errores; el interés legítimo es una conexión segura y funcional.

## 6. Transferencias a terceros países
Apple, Google y Cloudflare pueden tratar datos en EE. UU. Estas empresas están certificadas conforme al Marco de Privacidad de Datos UE-EE. UU.; además se aplican las cláusulas contractuales tipo de la Comisión Europea.

## 7. Conservación y eliminación
- Eliminas las vinculaciones y el registro en las apps (Desvincular) o eliminando las apps.
- Los mensajes de conexión en iCloud se eliminan tras unos cinco minutos.
- El anuncio del Mac se conserva hasta su próxima actualización. Si dejas de usar MacRemote Host, el proveedor lo elimina a petición por correo electrónico.

## 8. Tus derechos
Tienes derecho de acceso, rectificación, supresión, limitación del tratamiento, portabilidad de los datos y oposición a los tratamientos basados en el art. 6.1.f RGPD. Escribe a la dirección de correo indicada arriba. También puedes presentar una reclamación ante una autoridad de protección de datos.

## 9. Cambios
Si las apps cambian, esta política también puede cambiar. Siempre encontrarás la versión actual en ambas apps.
