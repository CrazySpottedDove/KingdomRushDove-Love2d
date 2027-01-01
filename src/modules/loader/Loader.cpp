#include "Loader.h"

#include "audio/Source.h"
#include "data/DataStream.h"
#include "image/CompressedImageData.h"
#include "image/ImageData.h"
#include "sound/Decoder.h"
#include "sound/SoundData.h"

#include <SDL3/SDL.h>
#include <algorithm>

namespace love
{
namespace loader
{

namespace
{

#ifdef LOVE_ANDROID
constexpr int MAX_THREADS = 4;
constexpr int MAX_IMAGES = 2;
constexpr size_t IMAGE_BUDGET = 48 * 1024 * 1024;
constexpr size_t EXO_BUDGET = 12 * 1024 * 1024;
#else
constexpr int MAX_THREADS = 16;
constexpr int MAX_IMAGES = 4;
constexpr size_t IMAGE_BUDGET = 128 * 1024 * 1024;
constexpr size_t EXO_BUDGET = 32 * 1024 * 1024;
#endif

constexpr int MAX_RUNNING[KIND_COUNT] = {MAX_IMAGES, 2, MAX_IMAGES, MAX_THREADS};
constexpr size_t MAX_BUFFERED[KIND_COUNT] = {8 * 1024 * 1024, EXO_BUDGET, IMAGE_BUDGET, 0};

} // anonymous namespace

Job::Job(Kind kind, const char *key, const char *path, bool stream, const std::shared_ptr<State> &owner)
	: kind(kind)
	, key(key)
	, path(path)
	, stream(stream)
	, owner(owner)
{
}

Loader::Loader()
	: Module(M_LOADER, "love.loader")
	, files(getInstance<filesystem::Filesystem>(M_FILESYSTEM))
	, sound(getInstance<sound::Sound>(M_SOUND))
	, audio(getInstance<audio::Audio>(M_AUDIO))
	, image(getInstance<image::Image>(M_IMAGE))
	, capacity(std::clamp(SDL_GetNumLogicalCPUCores() - 1, 1, MAX_THREADS))
{
	workers.reserve(capacity);
}

Loader::~Loader()
{
	{
		std::lock_guard<std::mutex> lock(mutex);
		stopping = true;
	}
	work.notify_all();
	for (auto thread : workers)
		SDL_WaitThread(thread, nullptr);
}

void Loader::load(Job &job)
{
	const char *path = job.path.c_str();
	if (job.kind == AUDIO)
	{
		job.type = &audio::Source::type;
		if (job.stream)
		{
			StrongRef<filesystem::File> file(files->openFile(path, filesystem::File::MODE_READ), Acquire::NORETAIN);
			StrongRef<sound::Decoder> decoder(sound->newDecoder(file, sound::Decoder::DEFAULT_BUFFER_SIZE), Acquire::NORETAIN);
			job.object.set(audio->newSource(decoder), Acquire::NORETAIN);
		}
		else
		{
			StrongRef<sound::SoundData> pcm;
			{
				StrongRef<filesystem::FileData> input(files->read(path), Acquire::NORETAIN);
				StrongRef<data::DataStream> stream(new data::DataStream(input), Acquire::NORETAIN);
				StrongRef<sound::Decoder> decoder(sound->newDecoder(stream, sound::Decoder::DEFAULT_BUFFER_SIZE), Acquire::NORETAIN);
				pcm.set(sound->newSoundData(decoder), Acquire::NORETAIN);
			}
			job.object.set(audio->newSource(pcm), Acquire::NORETAIN);
		}
		return;
	}

	StrongRef<filesystem::FileData> input(files->read(path), Acquire::NORETAIN);
	if (job.kind == FILE_BYTES)
	{
		job.bytes = input->getSize();
		job.object.set(input);
	}
	else if (job.kind == EXO)
	{
		job.exo = std::make_unique<PackedEXO>(input);
		job.bytes = job.exo->getSize();
	}
	else if (image->isCompressed(input))
	{
		auto data = image->newCompressedData(input, true);
		job.type = &image::CompressedImageData::type;
		job.object.set(data, Acquire::NORETAIN);
		job.bytes = data->getSize();
	}
	else
	{
		auto data = image->newImageData(input);
		job.type = &image::ImageData::type;
		job.object.set(data, Acquire::NORETAIN);
		job.bytes = data->getSize();
	}
}

bool Loader::take(std::list<Job> &job)
{
	// Short EXO and texture jobs can overtake a long sound queue. Never let
	// undrained images park a worker needed by a synchronous audio or EXO load.
	for (int kind = 0; kind < KIND_COUNT; kind++)
	{
		auto &queue = pending[kind];
		if (queue.empty() || running[kind] >= MAX_RUNNING[kind])
			continue;

		auto it = queue.begin();
		const size_t budget = MAX_BUFFERED[kind];
		if (budget > 0)
		{
			while (it != queue.end() && it->owner->buffered[kind] >= budget)
				++it;
			if (it == queue.end())
				continue;
		}

		running[kind]++;
		job.splice(job.end(), queue, it);
		return true;
	}
	return false;
}

void Loader::run()
{
	for (;;)
	{
		std::list<Job> job;
		{
			std::unique_lock<std::mutex> lock(mutex);
			work.wait(lock, [&] { return stopping || take(job); });
			if (stopping)
				return;
		}

		auto &item = job.front();
		auto state = std::move(item.owner);
		try
		{
			load(item);
		}
		catch (const std::exception &e)
		{
			item.error = e.what();
		}

		{
			std::lock_guard<std::mutex> lock(mutex);
			running[item.kind]--;
			if (!state->cancelled)
			{
				state->buffered[item.kind] += item.bytes;
				state->finished.splice(state->finished.end(), job);
			}
		}
		results.notify_all();
	}
}

love::Type Batch::type("LoadBatch", &Object::type);

Batch::Batch(Loader *loader)
	: loader(loader)
	, state(std::make_shared<State>())
{
}

Batch::~Batch()
{
	cancel();
}

void Batch::add(Kind kind, const char *key, const char *path, bool stream)
{
	if (!loader->files || (kind == IMAGE && !loader->image) || (kind == AUDIO && (!loader->audio || !loader->sound)))
		throw Exception("Required resource module is disabled.");
	std::lock_guard<std::mutex> lock(loader->mutex);
	if (state->cancelled)
		throw Exception("Cannot add work to a cancelled batch.");
	staged[kind].emplace_back(kind, key, path, stream, state);
	state->total++;
}

void Batch::start()
{
	std::unique_lock<std::mutex> lock(loader->mutex);
	// Grow only for work that can run concurrently. All batches and scenes
	// share the same worker limit, even during synchronous plugin loads.
	size_t count = 0;
	size_t submitted = 0;
	for (int i = 0; i < KIND_COUNT; i++)
	{
		submitted += staged[i].size();
		auto n = staged[i].size() + loader->pending[i].size() + loader->running[i];
		count += std::min(n, (size_t) MAX_RUNNING[i]);
	}
	if (submitted == 0)
		return;

	while (loader->workers.size() < std::min(count, (size_t) loader->capacity))
	{
		auto thread = SDL_CreateThread([](void *arg) -> int {
			static_cast<Loader *>(arg)->run();
			return 0;
		}, "love.loader", loader.get());
		if (!thread)
		{
			if (loader->workers.empty())
				throw Exception("Cannot start a resource worker: %s", SDL_GetError());
			break;
		}
		loader->workers.push_back(thread);
	}

	for (int i = 0; i < KIND_COUNT; i++)
		loader->pending[i].splice(loader->pending[i].end(), staged[i]);
	lock.unlock();
	if (submitted == 1)
		loader->work.notify_one();
	else
		loader->work.notify_all();
}

void Batch::poll(std::list<Job> &out, bool wait, size_t limit)
{
	std::unique_lock<std::mutex> lock(loader->mutex);
	for (auto &queue : staged)
		if (!queue.empty())
			throw Exception("Start the batch before polling it.");
	if (wait)
		loader->results.wait(lock, [&] { return !state->finished.empty() || state->delivered == state->total; });

	bool resume = false;
	while (!state->finished.empty() && out.size() < limit)
	{
		auto &item = state->finished.front();
		auto &bytes = state->buffered[item.kind];
		const size_t budget = MAX_BUFFERED[item.kind];
		const bool blocked = budget > 0 && bytes >= budget;
		bytes -= item.bytes;
		resume |= blocked && bytes < budget;
		out.splice(out.end(), state->finished, state->finished.begin());
	}
	state->delivered += out.size();
	lock.unlock();
	if (resume)
		loader->work.notify_all();
}

double Batch::getProgress() const
{
	std::lock_guard<std::mutex> lock(loader->mutex);
	return state->total == 0 ? 1.0 : (double) state->delivered / state->total;
}

void Batch::cancel()
{
	std::list<Job> discarded;
	{
		std::lock_guard<std::mutex> lock(loader->mutex);
		state->cancelled = true;
		if (state->total == state->delivered)
			return;
		state->delivered = state->total;
		for (auto &queue : staged)
			queue.clear();
		for (auto &queue : loader->pending)
			queue.remove_if([this](const Job &job) { return job.owner == state; });
		discarded.swap(state->finished);
	}
	loader->results.notify_all();
}

} // loader
} // love
