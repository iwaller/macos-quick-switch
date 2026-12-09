BIN := quick-switch
KARABINER_ASSETS := $(HOME)/.config/karabiner/assets/complex_modifications

.PHONY: build karabiner install clean

build: $(BIN)

$(BIN): quick-switch.swift
	xcrun swiftc -O $< -o $@

# 生成指向本目录程序的 Karabiner 规则，之后在 Karabiner-Elements 里启用
karabiner:
	mkdir -p "$(KARABINER_ASSETS)"
	sed 's#__QUICK_SWITCH__#$(CURDIR)/$(BIN)#g' karabiner/quick-switch.json > "$(KARABINER_ASSETS)/quick-switch.json"
	@echo "已生成 $(KARABINER_ASSETS)/quick-switch.json"
	@echo "在 Karabiner-Elements → Complex Modifications → Add predefined rule 里启用 Quick Switch"

install: build karabiner

clean:
	rm -f $(BIN)
