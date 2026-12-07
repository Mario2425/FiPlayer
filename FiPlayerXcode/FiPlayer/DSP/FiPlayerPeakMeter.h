#ifndef FIPLAYER_PEAK_METER_H
#define FIPLAYER_PEAK_METER_H

typedef struct FiPlayerPeakMeterState FiPlayerPeakMeterState;

FiPlayerPeakMeterState* fi_peak_meter_create(void);
void fi_peak_meter_record_input(
    FiPlayerPeakMeterState* state,
    double left_peak,
    double right_peak
);
void fi_peak_meter_record_output(
    FiPlayerPeakMeterState* state,
    double left_peak,
    double right_peak
);
void fi_peak_meter_read_and_reset(
    FiPlayerPeakMeterState* state,
    double* input_left_peak,
    double* input_right_peak,
    double* output_left_peak,
    double* output_right_peak
);
void fi_peak_meter_reset(FiPlayerPeakMeterState* state);
void fi_peak_meter_destroy(FiPlayerPeakMeterState* state);

#endif
