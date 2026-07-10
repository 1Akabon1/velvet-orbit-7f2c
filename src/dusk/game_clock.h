#pragma once

namespace dusk::game_clock {

// Amount of time that a simulation tick advances
constexpr float kSimPeriod = 1.0f / 30.0f;
constexpr float kUiMaximumDt = 0.05f;
constexpr float kUiInitialDt = 1.0f / 60.0f;

struct FrameTiming {
    // Amount of time elapsed in seconds since the last advance
    float dt;
    // Whether interpolation is active
    bool interpolating;
    // Run simulation and presentation separately (for interpolation, time scaling, or the
    // decoupled full-speed clock)
    bool separatePresentation;
    // Number of simulation ticks to run
    int numSimTicks;
};
extern FrameTiming g_frameTiming;

// True when the sim is paced against the wall clock (video.decoupleSimFromRender) with frame
// interpolation off. Mutually exclusive with interpolation, which drives the opposite arrangement.
bool decoupled_active();

// Advances the state machines that live inside mDoGph_Painter (fade, wipe, menu particles). The
// painter runs once per presented frame, so in decoupled mode these must be stepped here instead,
// once per sim tick, or they run at the render rate.
void advance_paint_side_calcs();

void initialize();
void reset();
const FrameTiming& advance();
void begin_sim_tick();
void commit_sim_tick();
float sample_interpolation_step();

float consume_interval(const void* consumer);

} // namespace dusk::game_clock
