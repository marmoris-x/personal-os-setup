import io, json, re, sys

msg = io.open(r"{{DEV}}\Temp\aistudio-sessions\msg01.txt", encoding="utf-8").read()
# boundaries: prompt starts at "AUFTRAG:", footer starts at "<system_identity>"
p = msg.find("AUFTRAG: VERFASSE AUSSCHLIESSLICH KAPITEL 1")
f = msg.find("<system_identity>")
if p < 0 or f < 0 or f <= p:
    print("BOUNDARIES NOT FOUND", p, f)
    sys.exit(1)
header = msg[:p]
prompt = msg[p:f]
footer = msg[f:]
out = r"{{HOME}}\.claude\skills\aistudio-batch\templates"
io.open(out + r"\header.txt", "w", encoding="utf-8", newline="\n").write(header)
io.open(out + r"\footer.txt", "w", encoding="utf-8", newline="\n").write(footer)
print("header", len(header), "prompt1", len(prompt), "footer", len(footer))
print("prompt start:", prompt[:60].replace("\n", " "))
print("prompt end:", prompt[-60:].replace("\n", " "))
