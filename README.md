<div align="center">

<img src="immagini/copertina.png" alt="Risorse Mac" width="100%">

# 🧠 Risorse Mac

**CPU, GPU, RAM, scambio e SSD nella barra dei menu del Mac: una voce a scelta nella barra, tutte nel menu.**

![Versione](https://img.shields.io/badge/versione-1.3-0D8C9E)
![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)
![Swift](https://img.shields.io/badge/Swift-AppKit-F05138?logo=swift&logoColor=white)
![Dipendenze](https://img.shields.io/badge/dipendenze-nessuna-2ea44f)
![Lingua](https://img.shields.io/badge/lingua-italiano-009246)

[Cosa fa](#-cosa-fa) · [Come si legge](#-come-si-legge) · [Installazione](#-installazione) · [Come funziona](#%EF%B8%8F-come-funziona) · [Novità](#-novità) · [I prompt usati](#-i-prompt-che-lhanno-creato)

</div>

---

## ✨ Cosa fa

| | |
|---|---|
| 🎯 **Una voce nella barra** | Scegli tu quale: basta cliccarla nel menu. Le altre restano nel menu. |
| 🏁 **La più usata o la più calda** | Se accendi l'opzione, la voce da mostrare si sceglie da sola. |
| 🔁 **Scambio RAM e SSD** | Quando la RAM usa l'SSD come memoria, sotto l'icona compare una doppia freccia, quasi in tempo reale. |
| 🌡️ **Calore** | Quando CPU, GPU o SSD scaldano, il valore si alterna con i gradi: arancioni, poi rossi. Nel menu, tre ondine sopra l'icona. |
| 🍃 **CPU e GPU frenate** | Un simbolino nell'angolo dell'icona: foglia col risparmio energetico, solo mentre la componente lavora sul serio; freccia in giù se è il calore a frenare il Mac. |
| 🔴 **Allerta** | Icona e numero diventano rossi quando il valore rallenta davvero il Mac. |
| 🪶 **Leggero** | Meno dell'1% di un core sul Mac di prova; si ferma a schermo spento e rallenta a batteria. |

> [!NOTE]
> Legge solo contatori e sensori del Mac: **non usa Internet** e non chiede permessi.

---

## 👀 Come si legge

<img src="immagini/stati.png" alt="Tutti i casi" width="80%">

| Nella barra | Significato |
|---|---|
| Percentuale | Quanto è usata la voce |
| MB/s o GB/s accanto all'SSD | Quanto sta lavorando: lettura più scrittura. Lo spazio libero si legge nel menu |
| GB accanto alle due frecce | Memoria spostata sull'SSD |
| Doppia freccia sotto la RAM | **Scambio in corso** (da 1 MB al secondo) |
| Gradi arancioni (`92°`) | **Caldo**: CPU e GPU da 85 °C, SSD da 60 °C |
| Gradi rossi (`103°`) | **Molto caldo**: CPU e GPU da 100 °C, SSD da 70 °C |
| Foglia verde su CPU o GPU | **Risparmio energetico** attivo e componente sopra il 40% per almeno 8 secondi; sparisce sotto il 25% |
| Freccia in giù arancione o rossa | macOS dice che il **calore** sta frenando il Mac: arancione serio, rosso critico |
| Tutto rosso | CPU, GPU o scambio al limite per almeno 8 secondi, RAM in forte pressione. Nel menu anche l'SSD, con meno del 5% libero (arancione sotto il 10%) |

Con la scelta automatica passa davanti, nell'ordine: una voce molto calda, una al limite, una calda, l'SSD quando supera i 500 MB/s per almeno 8 secondi, la più usata.

---

## 📦 Installazione

**Serve:** macOS 13 o più recente e gli strumenti per sviluppatori di Apple.

```bash
xcode-select --install          # solo la prima volta, se non li hai
git clone https://github.com/fabiopatimo02/risorse-mac.git
cd risorse-mac
./installa.sh
```

L'installazione compila l'app, la mette in `~/Applications` e la accende. Si riapre da sola all'accensione del Mac.

**Toglierla:** `./disinstalla.sh` (la sposta nel Cestino).

---

## ⚙️ Come funziona

```mermaid
flowchart LR
    A[Contatori del Mac<br>CPU, GPU, RAM, scambio, SSD] --> D[Risorse Mac<br>barra dei menu]
    B[Sensori di temperatura] -- ogni 4 s circa --> D
```

| File | Cosa fa |
|---|---|
| [`main.swift`](main.swift) | Tutta l'app: legge i contatori, sceglie la voce, disegna icona e menu. |
| [`smc.c`](smc.c) | Legge i sensori di temperatura, senza modificare niente. |
| [`installa.sh`](installa.sh) | Compila l'app, la firma e la accende. |

**Prove:**

```bash
APP="$HOME/Applications/Risorse Mac.app/Contents/MacOS/RisorseMac"
"$APP" --dati        # tutti i valori di adesso
"$APP" --soglie      # controlla colori, frecce e calore
"$APP" --piu-alto    # controlla la scelta automatica
```

---

## 🆕 Novità

| Versione | Data | Cosa è arrivato |
|---|---|---|
| **1.3** | 26/12/2026 | L'SSD nella barra mostra quanto sta lavorando, in MB/s, al posto dello spazio occupato. Lo spazio libero si legge solo nel menu |
| **1.2** | 25/12/2026 | Foglia e freccia in giù su CPU e GPU quando il risparmio energetico o il calore le frenano |
| **1.1** | 23/12/2026 | Nella barra il calore si legge in gradi, alternati alla percentuale, al posto delle ondine |
| **1.0** | 23/12/2026 | Prima versione: cinque voci, frecce dello scambio, ondine del calore, scelta automatica |

---

## 💬 I prompt che l'hanno creato

Il progetto è nato chiedendo le cose a Claude, una alla volta. Questi sono i messaggi principali, in ordine:

<details>
<summary><b>Mostra i 9 prompt</b></summary>

1. sapresti farmi il concept di un'altra status bar, a parte, che mi segna l'uso di cpu, gpu, ram e ssd del mac (ed eventualmente il memory swap tra ram e ssd)? una interfaccia che occupi poco spazio
2. come icona nella status bar vorrei un valore a mia scelta, dove accanto c'è l'icona
3. aggiungi che quando i valori sono troppo alti, tale da incidere sulle prestazioni del mac, i numeri diventano rossi
4. dammi anche l'opzione nel sottomenu per visualizzare il valore più alto come priorità nell'icona
5. come posso far comunicare dalla icona che la ram entra in memory swap?
6. quando i componenti scaldano, metti l'icona del caldo sopra l'icona interessata (tipo 3 ondine verticali sopra)
7. aggiungi anche come priorità la componente che scalda di più
8. ritorna com'era prima e usa l'opzione B *(la proposta con percentuale e gradi che si alternano)*
9. correggi il comportamento di come vedo i dati dell'ssd. non voglio vedere quanto spazio mi rimane, o meglio, lo vedo solo quando sto nel sottomenu. voglio vedere quanto lo si utilizza

</details>

> [!IMPORTANT]
> Apple non documenta i sensori di temperatura: i nomi usati qui sono provati solo su un MacBook Pro con chip **M4 Pro**. Su altri Mac il calore potrebbe non comparire; il resto non dipende da quei sensori. La RAM non ha un sensore affidabile, quindi non mostra il calore.

---

<div align="center">
<sub>Fatto su un Mac, in italiano, con Claude Code. Licenza MIT.</sub>
</div>
