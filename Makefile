PONYC ?= ponyc
PONY_FLAGS ?= -Dopenssl_4.0.x
BUILD_DIR ?= build
PREFIX ?= /usr/local/bin

.PHONY: all build test test-core test-tools test-agent test-cli test-tui install clean

all: build

build:
	@mkdir -p $(BUILD_DIR)
	$(PONYC) $(PONY_FLAGS) -p . . -o $(BUILD_DIR)

test: test-core test-tools test-agent test-cli test-tui
	@echo "=== All 5 test suites passed! ==="

test-core:
	@mkdir -p $(BUILD_DIR)
	$(PONYC) $(PONY_FLAGS) llmcore -o $(BUILD_DIR)
	./$(BUILD_DIR)/llmcore

test-tools:
	@mkdir -p $(BUILD_DIR)
	$(PONYC) llmtools -o $(BUILD_DIR)
	./$(BUILD_DIR)/llmtools

test-agent:
	@mkdir -p $(BUILD_DIR)
	$(PONYC) $(PONY_FLAGS) -p . llmagent -o $(BUILD_DIR)
	./$(BUILD_DIR)/llmagent

test-cli:
	@mkdir -p $(BUILD_DIR)
	$(PONYC) $(PONY_FLAGS) -p . llmcli -o $(BUILD_DIR)
	./$(BUILD_DIR)/llmcli

test-tui:
	@mkdir -p $(BUILD_DIR)
	$(PONYC) $(PONY_FLAGS) -p . llmtui -o $(BUILD_DIR)
	./$(BUILD_DIR)/llmtui

install: build
	install -m 755 $(BUILD_DIR)/PonyCoder $(PREFIX)/ponycoder

clean:
	rm -rf $(BUILD_DIR)
