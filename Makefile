PYTHON ?= python3
JOBS ?= 8
.PHONY: help setup linux windows android android-package upstream

help:
	@echo 'make setup | linux | windows | android | android-package GAME=/path/game.love | upstream'

setup linux:
	$(PYTHON) build.py $@ -j $(JOBS)

windows:
ifdef WSL_DISTRO_NAME
	bash platform/windows/build-wsl.sh $(JOBS)
else
	$(PYTHON) build.py windows -j $(JOBS)
endif

android:
	$(PYTHON) build.py android -j $(JOBS) $(if $(GAME),--game "$(GAME)") $(if $(filter 1,$(RELEASE)),--release)

android-package:
	$(if $(GAME),,$(error Specify GAME=/path/game.love))
	$(MAKE) android GAME="$(GAME)" RELEASE="$(RELEASE)"

upstream:
	@git remote get-url upstream >/dev/null 2>&1 || git remote add upstream https://github.com/love2d/love.git
	git fetch --no-tags upstream main
	git log --oneline HEAD..upstream/main
