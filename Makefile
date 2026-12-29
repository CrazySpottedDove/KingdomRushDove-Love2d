PYTHON ?= python3
JOBS ?= 8
PLAYER_FLAG = $(if $(filter 1,$(RELEASE)),--release)
.PHONY: help setup linux windows android android-package upstream

help:
	@echo 'make setup | linux | windows | android | android-package GAME=/path/game.love | upstream'
	@echo 'Add RELEASE=1 to build the player runtime in dist/release/'

setup:
	$(PYTHON) build.py $@ -j $(JOBS)

linux:
	$(PYTHON) build.py linux -j $(JOBS) $(PLAYER_FLAG)

windows:
ifdef WSL_DISTRO_NAME
	bash platform/windows/build-wsl.sh $(JOBS) $(PLAYER_FLAG)
else
	$(PYTHON) build.py windows -j $(JOBS) $(PLAYER_FLAG)
endif

android:
	$(PYTHON) build.py android -j $(JOBS) $(if $(GAME),--game "$(GAME)") $(PLAYER_FLAG)

android-package:
	$(if $(GAME),,$(error Specify GAME=/path/game.love))
	$(MAKE) android GAME="$(GAME)" RELEASE="$(RELEASE)"

upstream:
	@git remote get-url upstream >/dev/null 2>&1 || git remote add upstream https://github.com/love2d/love.git
	git fetch --no-tags upstream main
	git log --oneline HEAD..upstream/main
