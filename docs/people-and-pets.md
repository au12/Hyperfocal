# People & pets

Hyperfocal finds the faces, dogs and cats in your photos, groups them by who they are and lets you name them. Names you confirm go to the sidecars, where Lightroom, digiKam and Excire read them. It is on by default and can be turned off (`HYPERFOCAL_ML_FACES=false`, or `HYPERFOCAL_ML=false` for every AI feature): everything else works as before, and names other apps wrote are still read.

## How it works

- **The models run inside Hyperfocal, in a process of their own** (the AI engine: ONNX Runtime, on the CPU or an NVIDIA GPU). The server hands it a 2048-pixel upright JPEG of each photo over a local connection and gets back boxes and embeddings. The engine never opens your library and keeps nothing; if it crashes (a GPU driver, say), the server restarts it and carries on. Its models are downloaded into your app data folder the first time (see [Setting it up](#setting-it-up)).
- **Faces:** YuNet at three scales (faces from about 0.6% to the whole of the frame), aligned on five landmarks, then AuraFace embeddings. Each face gets a quality from how recognisable it is: masked, blurred, tiny and turned-away faces must match much more closely to count.
- **Dogs and cats:** RF-DETR Small finds them, and a pet re-identification model (DINOv2-based) tells individual animals apart. A cat the detector took for a dog still finds its look-alikes. A face you said is a dog or a cat gets a pet embedding of its head (the face's box, framed as a face's crop is), so it finds its pet too.
- **Eyes, for culling:** each face of at least 64 pixels is cropped from the photo as culling measures it (a RAW's half-size development) and sent for MediaPipe's face landmarks and blendshapes, which give a blink score per eye, about 25 ms a face on the CPU.
- **Who is who is decided in Hyperfocal.** Every face is compared with every known face (int8 vectors in memory, AVX2, with a sign-code prefilter: 340 MB for 600,000 faces). Its closest look-alikes vote, confirmed faces count more, and a clear winner is needed: a near tie between two people is left for you. A person is in a photo at most once, and "not this person" is never overruled. Faces that match nobody form unnamed groups with their look-alikes. After the first analysis the groups are formed again, best faces first, which gives cleaner groups than the order the photos happened to be analysed in.
- **Photos on screen come first,** then the rest of the library. The analysis pauses while you view photos, can be paused from the People view, and resumes after a restart. A photo is analysed again only when the file, its orientation or the models change; names carry over.

## Naming and reviewing

- **People & pets** (sidebar, or `Shift+P`) shows the named people and pets, then the unnamed groups, most photos first. Open a group, type a name, press Enter: its photos are named and the next group opens (the arrows in its header step through the groups). Typing a name that already exists merges the two. The names suggested as you type show each person's face. With more than a few people, a search field finds them by name.
- **New photos of someone you named are suggested** ("Anna?") until you say yes or no. A banner at the top of the view counts them and opens the first person to review. Each person has a *To review* list, least sure first, each face with how alike it is, with *Yes, all*; *Next to review* goes on to the next person. The faces are shown uncovered: tap or click to select them (a check marks the selected ones), hold and slide (or drag, or Shift-click) to select several, then confirm them, say they are not that person, move them to someone else, or say they are not faces at all (`Y` / `X` from the keyboard).
- **On a photo:** the info panel lists who is in it, with suggestions to confirm and unknown faces to name; pointing at a row outlines that face on the photo. `Shift+F` draws the boxes on the single view, where you can name them too. Click a name to see all of that person's photos (a filter you can combine with the others).
- **Photos with several people and pets.** *Filter → People & pets* lists who is in the photos on screen (the folder, the search, the other filters), most photos first, with their faces and how many photos each is in. Pick Clara, then Jonas, then Viktor, and the grid shows the photos with all three; after each pick the list shows only who is in photos with them (and in how many), so no pick ends in an empty grid. Type to find a name; up to eight at once. Suggestions count, as in the People view; faces marked *Not a face* don't.
- **Every face and animal has a menu** (a right-click, or holding it on a touch screen; its ⋯ button in the info panel and on the photo) in a person's sheet, the info panel and on the photo: yes or no to a suggestion, someone else, all photos of them, and the corrections below. Opened on one of several selected faces, it acts on all of them. On a phone it opens as a sheet from the bottom.
- **A profile photo:** *Use as Anna's profile photo* in a face's menu picks the face a person or pet is shown by; *Back to the automatic photo* (in their ⋯ menu) lets Hyperfocal pick the best view again.
- **Hide** a group of strangers (it keeps collecting them, out of sight), or **remove** a group (its faces become unknown again).
- **Every sidecar change is a history entry,** written in batches shortly after you name or confirm. Undoing one restores the sidecars and the names follow them back.

## Setting the detectors right

- **Not a face.** A pattern, a statue or a reflection taken for a face (or a toy for a dog): *Not a face* (*Not a dog or cat*) takes it out of the people and pets, the sidecars and culling (people counts, closed eyes, what sharpness is measured on), and it stays out when the photo is analysed again. *None of them are faces*, in an unnamed group's menu, does it for a whole group (a statue in every photo of a venue). The toast offers *Undo*, and the info panel lists what was marked on a photo, to point at (it is outlined on the photo) or restore.
- **It's a dog, It's a cat.** The face detector takes some dogs' and cats' faces for people's. Usually the animal detector finds the animal around it and the face is dropped, but not always. *It's a cat* turns such a face into a cat: it leaves the person it was given to (the name leaves the sidecar too), and the AI engine makes a pet embedding of its head, after which it is matched to your pets like any animal, a few seconds later. An unnamed group of them can be turned at once. It stays a cat when the photo is analysed again; *It's a dog* changes its species, and *It's a face after all* takes it back (the photo is then analysed again for the face).

![Correcting a detection: a cat's face taken for a person's, set right from its menu](screenshots/desktop-corrections.jpg)

- **Draw, adjust or delete a box.** Two dogs taken for one, a face the detector missed: *Edit boxes* (on the photo, with the faces shown) or *Add a missed face or pet* (info panel). Drag across the photo to draw a person, dog or cat; the AI engine looks at that part of the photo again, closer up, and when it finds the face or animal there the box snaps to it and is matched like any other. When it finds nothing, your box is kept as drawn (a face can then be named by hand). Tap a box to drag it or its corners, or delete it (`Delete`); `Enter` or *Done* ends editing. Boxes you drew or adjusted stay as they are when the photo is analysed again, and a detector's box you delete is marked *Not a face* so it does not come back.

## What is written

Only confirmed, named faces and pets are written, to the photo's sidecar:

| What | Where |
| --- | --- |
| A person | keyword `People\|Name` (`lr:hierarchicalSubject`, and `Name` in `dc:subject`) |
| A pet | keyword `Pets\|Name` |
| Where they are | MWG region (`mwg-rs:Regions`) of type `Face` or `Pet`, with the name |
| Who is shown | `Iptc4xmpExt:PersonInImage` (people) |

Going the other way, named face regions that Lightroom, digiKam or another app wrote name the face they cover when Hyperfocal analyses the photo, so names you already have carry over. A `People|Name` keyword with no region becomes a suggestion for the photo's only face. Taking a person's keyword off a photo by hand (in the info panel) means "not them": that face goes back to unknown. People and pets are renamed and merged in the People view, not in the keyword manager. Set `HYPERFOCAL_PEOPLE_XMP=false` to keep the names in Hyperfocal only.

## Setting it up

There is nothing to install: the AI features are part of the Hyperfocal image and on by default. On the first start the models are downloaded from their publishers into `/config/ml` (your app data folder), each checked against its sha256 before it is used, and the analysis starts as soon as they are in. The People & pets view and Settings show the download's progress.

| What | Download | Memory |
| --- | --- | --- |
| People & pets (faces, dogs, cats) | about 0.7 GB | about 1.2 GB |
| Search by content, Find similar, look-alikes | about 1 GB | 0.8 GB, 1.7 GB once a text search has loaded the text model |
| Closed eyes, for culling | none (7 MB, in the image) | about 60 MB |
| NVIDIA GPU runtime (ONNX Runtime's CUDA build, CUDA 13, cuDNN 9) | about 1.3 GB (2 GB on disk), only with a GPU | |

Only what is turned on is downloaded. To get the space back, turn a feature off and delete `ml` in the app data folder; what is still needed is fetched again.

**NVIDIA GPU (Unraid):** install the *Nvidia Driver* plugin (driver 580 or newer), then in the Hyperfocal template add `--runtime=nvidia` under **Extra Parameters** (Advanced View) and put your GPU's UUID (from the plugin's page) in **NVIDIA_VISIBLE_DEVICES**. With **AI device** on `auto` (the default), Hyperfocal uses the GPU when it can reach one and the CPU otherwise; Settings says which. The models' weights come to about 1.7 GB with every AI feature on (0.7 GB without search), so a 4 GB card is enough, and the GPU can be shared with Plex or Immich. With the GPU, set **photos in flight** to 3 or 4.

**Docker Compose:** see the commented `deploy` block in the [example](../README.md#docker-compose).

**Coming from the `hyperfocal-ml` container:** remove it, and `HYPERFOCAL_ML_URL` and `HYPERFOCAL_ML_TOKEN` from Hyperfocal (they are ignored now). The models and their preprocessing are the same, so nothing is analysed again.

AI settings (all optional):

| Variable | Default | Meaning |
| --- | --- | --- |
| `HYPERFOCAL_ML` | `true` | `false` turns every AI feature off: nothing is downloaded or run |
| `HYPERFOCAL_ML_DEVICE` | `auto` | `cpu`, `cuda`, or `auto` (an NVIDIA GPU when the container can reach one) |
| `HYPERFOCAL_ML_FACES` | `true` | People & pets (and the closed-eyes check, which looks at the faces found) |
| `HYPERFOCAL_ML_SEARCH` | `true` | Search by content, Find similar and look-alikes (`false`: 0.8–1.7 GB less memory) |
| `HYPERFOCAL_ML_EYES` | `true` | Culling's closed-eyes check |
| `HYPERFOCAL_ML_PET_DETECTOR` | `small` | `nano`: fewer small or half-hidden pets found, about 0.3 s a photo faster on a weak CPU (changing it analyses every photo again) |
| `HYPERFOCAL_ML_THREADS` | all cores | Threads per model on the CPU |
| `HYPERFOCAL_ML_WORKERS` | 1 (CPU), 2 (GPU) | Photos the engine analyses at once |
| `HYPERFOCAL_ML_GPU` | `0` | Which GPU, when the container sees several |
| `HYPERFOCAL_ML_GPU_MEM_MB` | – | Cap on the GPU memory ONNX Runtime takes |
| `HYPERFOCAL_ML_IDLE_MIN` | 15 (GPU), never (CPU) | Minutes without AI work before the engine stops and gives its memory back (on a GPU, all of it); the next search or new photo starts it again, in a few seconds. `0`: never |
| `HYPERFOCAL_ML_IDLE_NO_CLIENTS_MIN` | 2 (GPU), never (CPU) | The same while no browser has Hyperfocal open (a tab hidden for 2 minutes lets go). Background analysis keeps the engine awake until it is done. `0`: never |
| `HYPERFOCAL_ML_FACE_SCALES` | `1600,640,320` | Sizes faces are looked for at (long side, px) |
| `HYPERFOCAL_ML_DIR` | `$HYPERFOCAL_CONFIG/ml` | Where the models and the GPU runtime go |
| `HYPERFOCAL_ML_LOG` | `info` | The engine's log level (`debug` for more) |

## Speed

On the 2-vCPU test VM, a photo takes about 1–1.5 s on the CPU (faces at three scales, then dogs and cats), so a first pass over 100,000 photos takes a day and a half; a server CPU with more cores is proportionally faster, and new imports are analysed within minutes. The GPU was not measured on this VM.

Matching a new face against 600,000 known faces takes 3 ms there. Each face also keeps a 64-byte sign code (the signs of its vector after a fixed random rotation): codes are compared first, eight instructions each, and only faces whose codes are close enough are compared in full. That gives the same matches as comparing every vector (24 ms) but for about one in 2,000 right at the threshold. Forming the groups again matches faces in batches at about 1 ms a face against 600,000: 20 seconds for 100,000 faces and about 11 minutes for 600,000 (70 minutes without the codes). It runs after the first analysis and at most once a day after that, a chunk at a time, so your edits never wait for it.

## Models and licences

Every model is licensed for commercial use, downloaded from its publisher the first time it is needed, and checked against its sha256 (`server/src/ml/manifest.json`) before it is used. The two face-landmark models, which have no ONNX release, are converted once and kept in the repository (`ml/models`, with how they were made) and in the image:

| Model | Does | Licence |
| --- | --- | --- |
| [YuNet](https://github.com/opencv/opencv_zoo/tree/main/models/face_detection_yunet) 2026may (OpenCV Zoo) | finds faces and their landmarks | MIT |
| [AuraFace v1](https://huggingface.co/fal/AuraFace-v1) (ResNet100, ArcFace loss) | tells faces apart | Apache-2.0 |
| [RF-DETR](https://github.com/roboflow/rf-detr) Small / Nano (COCO) | finds dogs and cats | Apache-2.0 |
| [pet-recognition-base](https://huggingface.co/open-noodle/pet-recognition-base) | tells pets apart | Apache-2.0 |
| [SigLIP 2](https://huggingface.co/google/siglip2-base-patch16-224) base (Google; ONNX by onnx-community) | search by content, Find similar and look-alikes: image and text embeddings in one space | Apache-2.0 |
| [MediaPipe Face Landmarker](https://ai.google.dev/edge/mediapipe/solutions/vision/face_landmarker) v1: Face Mesh V2 and Blendshape V2 (Google; converted to ONNX) | closed eyes, for culling: face landmarks, then blink scores per eye | Apache-2.0 |

The engine runs them with [ONNX Runtime](https://onnxruntime.ai/) 1.29 (MIT): the CPU build is in the image; the CUDA build and NVIDIA's CUDA 13 and cuDNN 9 libraries (under NVIDIA's licences) are downloaded from PyPI, from the official wheels, only when a GPU is used. Its preprocessing reproduces OpenCV's (resizing, warping, rounding), so the thresholds tuned below hold: on test photos it finds the same faces and animals as the Python service it replaced, with the same scores and boxes and embeddings equal to within float16 rounding.

The face models most self-hosted apps use (InsightFace's `buffalo_l` and friends) are for non-commercial research only, so they are not used. AuraFace was trained on commercially licensed data and is a little less accurate than those on the hardest benchmarks; the matching thresholds were tuned on two weddings' worth of photos (crowds, veils, masks, profiles) to make few wrong suggestions rather than many groups.
