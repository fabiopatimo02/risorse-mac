#!/bin/bash
# Chiude Risorse Mac e la sposta nel Cestino. Per non lasciare l'avvio automatico, prima spegnilo dal menu dell'icona.
pkill -x RisorseMac
mv "$HOME/Applications/Risorse Mac.app" "$HOME/.Trash/" 2>/dev/null
echo "✓ Tolta (è nel Cestino)."
