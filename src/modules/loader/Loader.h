#pragma once

#include "common/Module.h"
#include "audio/Audio.h"
#include "filesystem/Filesystem.h"
#include "image/Image.h"
#include "sound/Sound.h"
#include "PackedEXO.h"

#include <array>
#include <atomic>
#include <condition_variable>
#include <list>
#include <memory>
#include <mutex>
#include <vector>

struct SDL_Thread;

namespace love
{
namespace loader
{

enum Kind { FILE_BYTES, EXO, IMAGE, AUDIO, KIND_COUNT };
struct State;

struct Job
{
	Job(Kind kind, const char *key, const char *path, bool stream, const std::shared_ptr<State> &owner);

	Kind kind;
	std::string key;
	std::string path;
	bool stream;
	std::shared_ptr<State> owner;

	std::string error;
	StrongRef<Object> object;
	Type *type = nullptr;
	std::unique_ptr<PackedEXO> exo;
	size_t bytes = 0;
};

// Running jobs keep only this state alive. No worker owns a module or Lua batch.
struct State
{
	size_t total = 0;
	size_t delivered = 0;
	std::atomic<bool> cancelled{false};
	std::array<size_t, KIND_COUNT> buffered = {};
	std::list<Job> finished;
};

class Batch;

class Loader final : public Module
{
public:
	Loader();
	~Loader() override;

private:
	friend class Batch;
	void run();
	void load(Job &job);
	bool take(std::list<Job> &job);

	StrongRef<filesystem::Filesystem> files;
	StrongRef<sound::Sound> sound;
	StrongRef<audio::Audio> audio;
	StrongRef<image::Image> image;

	const int capacity;
	std::vector<SDL_Thread *> workers;
	std::mutex mutex;
	std::condition_variable work;
	std::condition_variable results;
	std::array<std::list<Job>, KIND_COUNT> pending;
	std::array<int, KIND_COUNT> running = {};
	bool stopping = false;
};

class Batch final : public Object
{
public:
	static love::Type type;

	explicit Batch(Loader *loader);
	~Batch() override;

	void add(Kind kind, const char *key, const char *path, bool stream);
	void start();
	void poll(std::list<Job> &out, bool wait, size_t limit);
	double getProgress() const;
	bool isCancelled() const { return state->cancelled; }
	void cancel();

private:
	StrongRef<Loader> loader;
	std::shared_ptr<State> state;
	std::array<std::list<Job>, KIND_COUNT> staged;
};

} // loader
} // love
