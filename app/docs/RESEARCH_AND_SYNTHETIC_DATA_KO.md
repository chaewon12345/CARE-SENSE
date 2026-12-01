# CARE:SENSE | 가상 아동 A·B·C, 7일 개인화 기초 실험

## 핵심 설계
- **A, B**: 자폐 아동으로 설정한 허구의 프로필. 각각 **자신의** 7일간 평소 신호를 학습한다.
- **C**: 비자폐 아동으로 설정한 허구의 비교 프로필. 서술형 비교 자료이며 A/B 학습 또는 이상행동 판정에는 사용하지 않는다.
- 8일 차에는 세 사람 모두에게 인위적으로 생체신호 변화가 발생하도록 만들었으며, A/B에 대해서만 데모용 `확인 요청` 규칙을 시험한다.
- 합성 자료에서 세 프로필의 HR/EDA 차이는 **임의로 설정한 개인차**이지, ASD 여부에 따른 생체신호의 유효한 차이라는 실험 근거가 아니다.

## 파일
- `three_person_8days_15s_features_SYNTHETIC.csv`: A·B·C 3명 × 8일 × 6시간/일 × 15초 간격 = 34,560행. 30초 이동 구간을 15초마다 요약한 **가공 특징값**이며 원본 100 Hz 센서 파형이 아니다.
- `seven_day_personalized_baselines.csv`: 사람별·활동별 평균, 표준편차, 90백분위수.
- `day8_replay_with_demo_alerts_SYNTHETIC.csv`: 8일 차 신호 및 시연용 상태. C는 `comparator_observation_only`.
- `day8_demo_alert_log.csv`: A/B의 스크립트상 확인 요청 기록.
- `generate_and_evaluate.py`: 합성 자료 생성 및 규칙 기반 데모 평가(재현 가능 시드).
- `train_personal_models.py`: A/B 각각의 7일 합성 데이터에 **개별 IsolationForest 비지도 이상치 모델**을 학습한다. C 데이터는 학습에서 제외.
- `novelty_person_A_S...joblib`, `novelty_person_B_S...joblib`: Python 전용 비지도 모델. Flutter 앱에 연결되지는 않았다.
- `ab_personal_model_training_report.json`: 학습 데이터량과 합성 8일 차 이상치 분포.
- `metadata.json`: 생성 기준과 한계.

## 실행

```bash
python3 generate_and_evaluate.py
python3 train_personal_models.py
```

`scikit-learn`, `numpy`, `joblib`가 있어야 한다. 합성 모델은 **위험도 분류 모델이 아니다**. 자폐 아동에게 쓰는 임상 모델도 아니며 진단, 자해 예측, 감정 판독 정확도를 주장할 수 없다.

## 연구 근거와 적용 범위

1. Lamb, R., Owens, T., et al. (2026). *Predicting behavioral escalation in students with autism using physiological and movement data*. **Frontiers in Psychiatry**. https://doi.org/10.3389/fpsyt.2026.1850879
   - 자폐 학생 30명의 HRV, GSR, 움직임과 행동 악화 전/평상시의 **집단 차이**를 보고. ASD 대 비자폐 대조군 연구가 아님.
   - 표의 SCR 0.11/0.22 µS는 피부전도도의 절대 수준이 아니라 **반응 진폭**. RMSSD 36.5/24.8 ms는 심박수(bpm)가 아님.
   - 실제 현장에서 전향적으로 검증된 경보 시스템이 아닌 후향적 분석.
2. *Comparative Analysis of Electrodermal Activity Metrics and Their Association with Child Behavior in Autism Spectrum Disorder* (2024). https://pmc.ncbi.nlm.nih.gov/articles/PMC10901449/
   - 자폐 아동·청소년의 EDA와 행동의 관련성, 여러 지표의 비교. 자폐인과 비자폐인 간 EDA 차이의 문헌 결과가 혼재한다는 점을 명시.
3. *Is autonomic function during resting-state atypical in Autism: A systematic review of evidence* (2021). https://pubmed.ncbi.nlm.nih.gov/33662443/
   - 안정 시 자율신경계 측정의 이질성과 연구 조건 차이를 강조. 단일 표준 HR/EDA 임계값으로 ASD를 구별할 근거가 부족함.

## 제대로 된 후속 검증 설계
- 실제 미성년자 수집은 보호자 동의·아동 동의 가능 범위·연구윤리 및 개인정보보호 확인이 선행되어야 함.
- 개인별 안정/학습/이동/놀이 상태에서 여러 날의 센서 데이터와 품질 정보를 수집.
- 지도학습으로 행동 악화 **예측**을 하려면 사건 유형·시각 라벨이 필요. 이벤트 전 구간을 학습·평가로 분리해 정보 누출 방지.
- 건강상 필요에 따라 아이가 편안한 방법으로 지원받을 수 있게 하며, 반복 움직임 자체를 위험으로 간주하지 않음.
- 기기의 진동·조명은 감각민감성과 사용자 선호를 우선 고려. 안전 및 의료적 결정을 대신하지 않음.
